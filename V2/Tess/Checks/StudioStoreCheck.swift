import Foundation
import CoreGraphics
import ImageIO

@main @MainActor struct StudioStoreCheck {
    static let files = FileManager.default

    static func image(width: Int = 8) -> CGImage {
        let bitmap = CGContext(data: nil, width: width, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width / 2, height: 4))
        return bitmap.makeImage()!
    }

    static func permissions(_ url: URL) throws -> Int {
        try files.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int
    }

    static func contents(_ url: URL) throws -> [String] {
        try files.contentsOfDirectory(atPath: url.path).sorted()
    }

    static func main() async throws {
        let directory = files.temporaryDirectory.appendingPathComponent("studio-check-\(UUID())", isDirectory: true)
        defer { try? files.removeItem(at: directory) }
        let root = directory.appendingPathComponent("Studio", isDirectory: true)
        let store = StudioStore(directory: directory)
        precondition(store.documents.isEmpty && store.selected == nil && store.error == nil)
        let mode = try permissions(root)
        precondition(mode == 0o700)
        precondition(!store.append(kind: .image, text: "缺图") && store.documents.isEmpty)
        precondition(!store.append(kind: .image, text: "超限", image: image(width: 16_385)))
        let empty = try contents(root)
        precondition(empty.isEmpty)
        precondition(store.append(kind: .voice, text: "一段口述"))
        let first = store.selectedID!
        let file = root.appendingPathComponent(first.uuidString + ".json")
        let docMode = try permissions(file)
        precondition(docMode == 0o600 && store.error == nil)
        for i in 1...12 {
            precondition(store.update { $0.title = "稿件 \(i)" })
        }
        precondition(store.hasPendingChanges)
        try await Task.sleep(for: .milliseconds(550))
        let persisted = StudioStore(directory: directory)
        precondition(!store.hasPendingChanges && persisted.selected?.title == "稿件 12")
        precondition(store.append(kind: .text, text: "附注"))
        precondition(store.append(kind: .snippet, text: "原样  保留\n第二行"))
        precondition(store.append(kind: .table, text: "名称\t金额\n样例\t10.20"))
        let crop = image().cropping(to: CGRect(x: 2, y: 1, width: 4, height: 2))!
        precondition(store.append(kind: .image, text: "截图", image: crop))
        let picture = store.selected!.blocks.last!
        let png = store.imageURL(picture.imageID!)
        let imageMode = try permissions(png)
        let source = CGImageSourceCreateWithURL(png as CFURL, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(imageMode == 0o600 && CGImageSourceGetType(source) as String? == "public.png")
        precondition(decoded.width == 4 && decoded.height == 2)
        let check = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        check.draw(decoded, in: CGRect(x: 0, y: 0, width: 4, height: 2))
        let bytes = check.data!.assumingMemoryBound(to: UInt8.self)
        precondition(bytes[0] > 245 && bytes[1] < 10 && bytes[2] < 10)
        precondition((12..<16).allSatisfy { bytes[$0] > 245 }, "Transparent content was not flattened onto white")
        precondition(store.append(kind: .feedback, text: "① 调整标题", image: image()))
        let feedback = store.selected!.blocks.last!
        let secondPNG = store.imageURL(feedback.imageID!)
        precondition(png != secondPNG)
        precondition(store.update { doc in
            doc.blocks.swapAt(0, 4)
            doc.blocks[0].included = false
            doc.blocks[4].text = "重新口述"
            doc.pinned = true
            doc.format = "markdown"
            doc.output = "编辑稿"
            doc.outputSource = "sample"
            doc.revisions = [StudioRevision(label: "旧稿", text: "上一版")]
        })
        let prior = store.selected!
        precondition(!store.update { $0.id = UUID() })
        precondition(!store.update { $0.blocks.append(picture) })
        precondition(!store.update { $0.blocks[0].imageID = UUID() })
        precondition(!store.update { $0.revisions.append(prior.revisions[0]) })
        precondition(store.selected == prior)
        precondition(store.create(title: "第二篇"))
        let second = store.selectedID!
        precondition(first != second && !store.hasPendingChanges)
        precondition(store.update { $0.output = "第二份内容" })
        store.select(first)
        let reopened = StudioStore(directory: directory)
        precondition(reopened.selected == prior && reopened.error == nil)
        precondition(reopened.documents.first { $0.id == second }?.output == "第二份内容")
        precondition(reopened.selected?.blocks.first?.imageID == picture.imageID)
        precondition(reopened.selected?.blocks.last?.imageID == feedback.imageID)
        precondition(store.update { doc in
            var copy = picture
            copy.id = UUID()
            doc.blocks.append(copy)
        })
        precondition(store.update { $0.blocks.removeFirst() })
        precondition(store.flush() && files.fileExists(atPath: png.path))
        precondition(store.update { $0.blocks.removeLast() })
        precondition(!files.fileExists(atPath: png.path) && files.fileExists(atPath: secondPNG.path))
        precondition(store.selected?.output == prior.output && store.selected?.revisions == prior.revisions)
        precondition(store.delete(first) && store.selectedID == second)
        precondition(!files.fileExists(atPath: secondPNG.path) && !files.fileExists(atPath: file.path))
        precondition(store.delete(second) && !store.delete(second))
        precondition(StudioStore(directory: directory).documents.isEmpty)
        print("Studio: empty state, 300 ms autosave, paragraphs, history, switching, cropped PNG privacy, permissions and reference cleanup passed.")
        checkSizeLimit(directory: directory)
        print("Studio: oversized snapshots and JSON escapes rejected before autosave, valid edits and switching preserved.")
        try checkFailures(directory: directory)
        print("Studio: read errors, interrupted writes, stale edits, delete rollback, symlink and bad-file isolation passed.")
    }

    static func checkSizeLimit(directory: URL) {
        let store = StudioStore(directory: directory)
        precondition(store.create(title: "Other"))
        let other = store.selectedID!
        precondition(store.create(title: "Large"))
        let large = store.selectedID!
        let mib = 1024 * 1024
        let part = String(repeating: "a", count: 2 * mib - 1)
        precondition(store.update { doc in
            doc.blocks = (0..<9).map { _ in StudioBlock(text: part) }
        })
        let before = store.selected!
        precondition(!store.update { doc in
            doc.revisions.append(StudioRevision(text: String(repeating: part, count: 9)))
        })
        precondition(store.selected == before && store.error?.contains("32 MiB") == true)
        precondition(store.flush() && StudioStore(directory: directory).selected == before)
        // The raw strings fit, but escaping the control characters crosses the JSON limit.
        store.chinese = false
        precondition(!store.update { $0.output = String(repeating: "\u{1}", count: 3 * mib) })
        precondition(store.selected == before && !store.hasPendingChanges && store.error?.contains("32 MiB") == true)
        precondition(store.update { $0.output = "Edited after rejection" })
        store.select(other)
        precondition(store.selectedID == other && !store.hasPendingChanges && store.error == nil)
        store.select(large)
        precondition(StudioStore(directory: directory).selected?.output == "Edited after rejection")
        precondition(store.delete(large) && store.delete(other))
    }

    static func checkFailures(directory: URL) throws {
        let root = directory.appendingPathComponent("Studio", isDirectory: true)
        let store = StudioStore(directory: directory, chinese: false)
        precondition(store.create(title: "Untouched"))
        let first = store.selectedID!
        precondition(store.create(title: "Target"))
        let second = store.selectedID!
        precondition(store.append(kind: .image, text: "original", image: image()))
        let original = store.selected!
        let imageURL = store.imageURL(original.blocks[0].imageID!)
        let file = root.appendingPathComponent(second.uuidString + ".json")
        let prior = try Data(contentsOf: file)
        let names = try contents(root)
        let damaged = Data("not a document".utf8)
        try damaged.write(to: file)
        precondition(!store.delete(second) && store.selected == original)
        precondition(!store.append(kind: .feedback, text: "must roll back", image: image()))
        let after = try contents(root)
        precondition(names == after && store.selected == original)
        precondition(!store.update { $0.blocks.removeAll() })
        precondition(files.fileExists(atPath: imageURL.path) && store.selected == original)
        let isolated = StudioStore(directory: directory)
        precondition(isolated.documents.count == 1 && isolated.selectedID == first && isolated.error != nil)
        precondition(isolated.create() && isolated.delete(isolated.selectedID!))
        let preserved = try Data(contentsOf: file)
        precondition(preserved == damaged && files.fileExists(atPath: imageURL.path))
        try prior.write(to: file)
        let backup = directory.appendingPathComponent("paused")
        try files.moveItem(at: root, to: backup)
        try damaged.write(to: root)
        precondition(store.update { $0.output = "Retry this" })
        precondition(!store.flush() && store.hasPendingChanges && store.error?.contains("save") == true)
        store.select(first)
        precondition(store.selectedID == second && store.selected?.output == "Retry this")
        precondition(!store.create() && !store.delete(second))
        let unmodified = try Data(contentsOf: backup.appendingPathComponent(file.lastPathComponent))
        precondition(unmodified == prior)
        try files.removeItem(at: root)
        try files.moveItem(at: backup, to: root)
        precondition(store.flush() && !store.hasPendingChanges && store.error == nil)
        let fresh = StudioStore(directory: directory)
        // The independent recovery window most recently selected the first readable document.
        fresh.select(second)
        precondition(fresh.selected?.output == "Retry this")
        precondition(store.update { $0.output = "Newer version" })
        precondition(store.flush())
        precondition(fresh.update { $0.output = "Obsolete version" })
        precondition(!fresh.flush() && !fresh.delete(second))
        precondition(StudioStore(directory: directory).selected?.output == "Newer version")
        let outside = directory.appendingPathComponent("unrelated")
        try damaged.write(to: outside)
        try files.removeItem(at: imageURL)
        try files.createSymbolicLink(at: imageURL, withDestinationURL: outside)
        let brokenImage = StudioStore(directory: directory)
        precondition(brokenImage.selectedID == second && brokenImage.error != nil)
        precondition(brokenImage.imageURL(original.blocks[0].imageID!) != imageURL)
        precondition(brokenImage.delete(second))
        let untouched = try Data(contentsOf: outside)
        precondition(untouched == damaged)
        try files.moveItem(at: root, to: backup)
        try files.createSymbolicLink(at: root, withDestinationURL: backup)
        let redirected = StudioStore(directory: directory)
        precondition(redirected.error != nil && !redirected.create())
    }
}
