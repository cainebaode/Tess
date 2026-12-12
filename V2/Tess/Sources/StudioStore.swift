import Foundation
import Observation
import CoreGraphics
import ImageIO
import CryptoKit
import Darwin

struct StudioBlock: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case voice, text, image, feedback, table, snippet }
    var id = UUID()
    var kind: Kind = .text
    var text = ""
    var imageID: UUID? = nil
    var included = true
}

struct StudioRevision: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    var label = ""
    var text = ""
}

struct StudioDocument: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var title = ""
    var updatedAt = Date()
    var pinned = false
    var blocks: [StudioBlock] = []
    var output = ""
    var revisions: [StudioRevision] = []
    var format = "plain"
    var outputSource: String? = nil

    fileprivate var imageIDs: Set<UUID> { Set(blocks.compactMap(\.imageID)) }
    fileprivate var valid: Bool {
        Set(blocks.map(\.id)).count == blocks.count && Set(revisions.map(\.id)).count == revisions.count
            && blocks.allSatisfy { $0.kind != .image || $0.imageID != nil }
            && updatedAt.timeIntervalSince1970.isFinite && revisions.allSatisfy { $0.date.timeIntervalSince1970.isFinite }
    }
}

/// A document is committed by replacing its JSON file. Attachments are immutable:
/// publish new pixels before adding a reference, retire old pixels only after removing it.
@MainActor @Observable final class StudioStore {
    private(set) var documents: [StudioDocument] = []
    private(set) var selectedID: UUID?
    private(set) var hasPendingChanges = false
    var selected: StudioDocument? { documents.first { $0.id == selectedID } }
    var error: String?
    var chinese: Bool

    private let root: URL
    private let files = FileManager.default
    nonisolated private static let maxBytes = 32 * 1024 * 1024
    @ObservationIgnored private var saved: [UUID: SHA256.Digest] = [:]
    @ObservationIgnored private var pending: Task<Void, Never>?
    private enum Issue: Error { case changed, invalid, tooLarge, image }

    init(directory: URL, chinese: Bool = true) {
        self.chinese = chinese
        root = directory.appendingPathComponent("Studio", isDirectory: true)
        do {
            try prepareDirectory()
            var damaged = false
            let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for url in entries where url.pathExtension == "json" {
                do {
                    let data = try read(url)
                    let document = try JSONDecoder().decode(StudioDocument.self, from: data)
                    guard url.lastPathComponent == documentURL(document.id).lastPathComponent,
                          document.valid, saved[document.id] == nil else { throw Issue.invalid }
                    saved[document.id] = SHA256.hash(data: data)
                    documents.append(document)
                    if !document.imageIDs.allSatisfy({ safeImage($0) }) { damaged = true }
                } catch { damaged = true }
            }
            documents.sort { $0.updatedAt > $1.updatedAt }
            let last = (try? read(selectionURL)).flatMap { UUID(uuidString: String(decoding: $0, as: UTF8.self)) }
            selectedID = documents.first { $0.id == last }?.id ?? documents.first?.id
            if damaged {
                self.error = tr("部分文稿或附件无法读取，原文件已保留。", "Some documents or attachments are unreadable. Their files were kept.")
            }
        } catch {
            self.error = tr("无法打开工作台目录，请检查访问权限。", "Cannot open the workspace folder. Check file permissions.")
        }
    }

    @discardableResult func create(title: String = "") -> Bool {
        guard flush() else { return false }
        let document = StudioDocument(title: title)
        do {
            try commit(document)
            documents.insert(document, at: 0)
            rememberSelection(document.id)
            return true
        } catch { return fail(error) }
    }

    func select(_ id: UUID) {
        guard id != selectedID, documents.contains(where: { $0.id == id }), flush() else { return }
        rememberSelection(id)
    }

    @discardableResult func update(_ change: (inout StudioDocument) -> Void) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == selectedID }) else { return false }
        let previous = documents[index]
        var next = previous
        change(&next)
        guard selected == previous, documents.indices.contains(index), documents[index].id == previous.id,
              previous.id == next.id, next.valid, next.imageIDs.isSubset(of: previous.imageIDs) else {
            return fail(Issue.invalid)
        }
        guard next != previous else { return true }
        next.updatedAt = Date()
        let retired = previous.imageIDs.subtracting(next.imageIDs)
        if !retired.isEmpty {
            do { try commit(next) } catch { return fail(error) }
            documents[index] = next
            retire(retired)
        } else {
            do { try checkSize(next) } catch {
                // Save any earlier valid edit now, so its timer cannot dismiss this warning.
                guard flush() else { return false }
                return fail(error)
            }
            documents[index] = next
            hasPendingChanges = true
            pending?.cancel()
            pending = Task {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                self.pending = nil
                self.flush()
            }
        }
        return true
    }

    @discardableResult func flush() -> Bool {
        pending?.cancel()
        pending = nil
        guard hasPendingChanges else { return true }
        guard let document = selected else { return fail(Issue.invalid) }
        do {
            try commit(document)
            return true
        } catch { return fail(error) }
    }

    @discardableResult func append(kind: StudioBlock.Kind, text: String, image: CGImage? = nil) -> Bool {
        guard kind != .image || image != nil else { return fail(Issue.image) }
        var next = selected ?? StudioDocument()
        var added: UUID?
        do {
            if let image {
                let id = UUID()
                let data = try Self.pixels(image)
                try prepareDirectory()
                try publish(data, at: pngURL(id), new: true)
                added = id
            }
            next.blocks.append(StudioBlock(kind: kind, text: text, imageID: added))
            next.updatedAt = Date()
            try commit(next)
            if let index = documents.firstIndex(where: { $0.id == next.id }) {
                documents[index] = next
            } else {
                documents.insert(next, at: 0)
                rememberSelection(next.id)
            }
            return true
        } catch {
            if let added { retire([added]) }
            return fail(error)
        }
    }

    @discardableResult func delete(_ id: UUID) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == id }), flush() else { return false }
        do {
            try prepareDirectory()
            try verify(id)
            guard unlink(documentURL(id).path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            saved[id] = nil
            let old = documents.remove(at: index)
            error = nil
            if selectedID == id { rememberSelection(documents.first?.id) }
            retire(old.imageIDs)
            return true
        } catch { return fail(error) }
    }

    func imageURL(_ imageID: UUID) -> URL {
        safeImage(imageID) ? pngURL(imageID) : root.appendingPathComponent(".unavailable")
    }

    private var selectionURL: URL { root.appendingPathComponent("selection") }
    private func documentURL(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }
    private func pngURL(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".png") }

    // Selection is a convenience, not part of a document transaction.
    private func rememberSelection(_ id: UUID?) {
        selectedID = id
        do {
            try prepareDirectory()
            try publish(Data((id?.uuidString ?? "").utf8), at: selectionURL)
        } catch {
            self.error = tr("未能保存上次打开的位置。", "Could not remember the last open document.")
        }
    }

    private func checkSize(_ document: StudioDocument) throws {
        var bytes = document.title.utf8.count + document.format.utf8.count + document.output.utf8.count
        bytes += document.outputSource?.utf8.count ?? 0
        for block in document.blocks { bytes += block.text.utf8.count }
        for revision in document.revisions { bytes += revision.label.utf8.count + revision.text.utf8.count }
        guard bytes <= Self.maxBytes else { throw Issue.tooLarge }

        // Each UTF-8 byte expands to at most six JSON bytes. Each record's keys, IDs,
        // dates and punctuation fit in 256 bytes. Skip encoding on ordinary keystrokes.
        let overhead = 256 * (1 + document.blocks.count + document.revisions.count)
        if overhead + 6 * bytes > Self.maxBytes { _ = try encoded(document) }
    }

    private func encoded(_ document: StudioDocument) throws -> Data {
        let data = try JSONEncoder().encode(document)
        guard data.count <= Self.maxBytes else { throw Issue.tooLarge }
        return data
    }

    private func commit(_ document: StudioDocument) throws {
        let data = try encoded(document)
        try prepareDirectory()
        let url = documentURL(document.id)
        let new = saved[document.id] == nil
        if !new { try verify(document.id) }
        try publish(data, at: url, new: new)
        saved[document.id] = SHA256.hash(data: data)
        pending?.cancel()
        pending = nil
        hasPendingChanges = false
        error = nil
    }

    private func verify(_ id: UUID) throws {
        guard let expected = saved[id], let data = try? read(documentURL(id)),
              SHA256.hash(data: data) == expected else { throw Issue.changed }
    }

    private func prepareDirectory() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try files.attributesOfItem(atPath: root.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Issue.invalid }
        if attributes[.posixPermissions] as? Int != 0o700 {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        }
    }

    private func read(_ url: URL) throws -> Data {
        let attributes = try files.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? Int, bytes <= Self.maxBytes else { throw Issue.invalid }
        return try Data(contentsOf: url)
    }

    private func publish(_ data: Data, at url: URL, new: Bool = false) throws {
        let staging = root.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { unlink(staging.path) }
        try data.write(to: staging, options: .withoutOverwriting)
        guard chmod(staging.path, 0o600) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        let result = renamex_np(staging.path, url.path, new ? UInt32(RENAME_EXCL) : 0)
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private func retire(_ images: Set<UUID>) {
        for id in images where !documents.contains(where: { $0.blocks.contains { $0.imageID == id } }) {
            if unlink(pngURL(id).path) != 0 && errno != ENOENT {
                error = tr("文稿已保存，部分附件未能移除。", "Document saved. Some attachments could not be removed.")
            }
        }
    }

    private func safeImage(_ id: UUID) -> Bool {
        let url = pngURL(id)
        guard let folder = try? files.attributesOfItem(atPath: root.path),
              folder[.type] as? FileAttributeType == .typeDirectory,
              let info = try? files.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let bytes = info[.size] as? Int, bytes > 0, bytes <= Self.maxBytes,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        return Self.fits(w, h)
    }

    nonisolated private static func fits(_ width: Int, _ height: Int) -> Bool {
        (1...16_384).contains(width) && (1...16_384).contains(height) && width * height <= 32_000_000
    }

    nonisolated static func pixels(_ image: CGImage) throws -> Data {
        let w = image.width, h = image.height
        guard fits(w, h), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Issue.image }
        // A fresh opaque bitmap discards source metadata, cropped-out pixels and hidden RGB beneath alpha.
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        let data = NSMutableData()
        guard let copy = context.makeImage(),
              let writer = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw Issue.image }
        CGImageDestinationAddImage(writer, copy, nil)
        guard CGImageDestinationFinalize(writer), data.length <= maxBytes else { throw Issue.image }
        return data as Data
    }

    private func tr(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private func fail(_ cause: Error) -> Bool {
        switch cause {
        case Issue.changed:
            error = tr("本机文稿已变化或无法读取，未覆盖文件。请先复制当前内容。", "The file changed or is unreadable. Your edits were not written. Copy them first.")
        case Issue.invalid:
            error = tr("文稿或附件信息无效，未保存。", "Invalid document or attachment. Changes were not saved.")
        case Issue.tooLarge:
            error = tr("文稿超过 32 MiB，请拆分内容。", "Document exceeds 32 MiB. Split it into smaller documents.")
        case Issue.image:
            error = tr("无法保存图片。每张最多 3,200 万像素，单边 16,384 像素，PNG 不超过 32 MiB。",
                       "Cannot save this image. Use up to 32 MP, 16,384 pixels per side and 32 MiB per PNG.")
        default:
            error = tr("工作台未能保存，请检查空间和权限后重试。", "Could not save the workspace. Check space and permissions and try again.")
        }
        return false
    }
}
