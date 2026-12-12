import AppKit
import ImageIO
import PDFKit

/// Synthetic blocks, PNG data and the optional loopback fixture only.
@main struct StudioCompositionCheck {
    @MainActor static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }

        let first = UUID(), second = UUID()
        let blocks = [
            StudioBlock(kind: .voice, text: "周五交付"),
            StudioBlock(kind: .image, text: "", imageID: first),
            StudioBlock(kind: .snippet, text: "excluded-secret", imageID: UUID(), included: false),
            StudioBlock(kind: .feedback, text: "修复两项\n保留 3,800 元", imageID: second)
        ]
        var document = StudioDocument(title: "private-title", blocks: blocks)
        let initial = StudioComposition(document)
        precondition(initial.text == "周五交付\n\n修复两项\n保留 3,800 元" && initial.imageIDs == [first, second])
        precondition(!initial.edited && !initial.needsReview)
        document.format = "tasks"
        precondition(StudioComposition(document).text == "- [ ] 周五交付\n- [ ] 修复两项\n      保留 3,800 元")
        document.format = "feedback"
        precondition(StudioComposition(document).text == "1. 周五交付\n2. 修复两项\n   保留 3,800 元")
        document.format = "markdown"
        document.blocks.append(StudioBlock(kind: .table, text: "项目\t金额\n费用\t-3.50"))
        let markdown = StudioComposition(document).text
        precondition(markdown.hasPrefix("# private-title\n\n周五交付") && markdown.contains("tsv\n项目\t金额\n费用\t-3.50\n"))
        document.format = "feedback"
        precondition(StudioComposition(document).text.contains("费用  |  -3.50"))
        document = StudioDocument(title: "private-title", blocks: blocks)
        initial.replace(&document, text: "", label: "before editing")
        precondition(StudioComposition(document).text.isEmpty && StudioComposition(document).edited)
        precondition(document.revisions.first?.text == initial.text && document.blocks == blocks)
        StudioComposition(document).replace(&document, text: "my draft")
        precondition(!StudioComposition(document).needsReview)
        document.blocks[0].included = false
        var view = StudioComposition(document)
        precondition(view.text == "my draft" && view.needsReview)
        view.replace(&document, text: "revised")
        precondition(StudioComposition(document).needsReview)
        StudioComposition(document).compose(&document, format: .plain, label: "rebuild")
        precondition(document.revisions.first?.text == "revised" && !StudioComposition(document).needsReview)
        precondition(StudioComposition(document).text == blocks.last?.text)
        let old = document.revisions.last!.text
        StudioComposition(document).replace(&document, text: old, label: "restore", restored: true)
        precondition(StudioComposition(document).text == old && StudioComposition(document).needsReview)
        precondition(document.revisions.first?.text == blocks.last?.text)
        for i in 0..<25 {
            view = StudioComposition(document)
            view.replace(&document, text: "draft-\(i)", label: "version")
        }
        precondition(document.revisions.count == StudioComposition.versionLimit && document.revisions.first?.text == "draft-23")
        let roundTrip = try JSONDecoder().decode(StudioDocument.self, from: JSONEncoder().encode(document))
        precondition(roundTrip == document && StudioComposition(roundTrip).needsReview)
        print("Local composition, four formats, included order, independent empty edits, stale drafts and version recovery passed.")

        let urls = [first, second].enumerated().map { index, id in
            let url = root.appendingPathComponent(id.uuidString + ".png")
            let context = CGContext(data: nil, width: 24 + index, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            let properties: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "hidden-metadata"]]
            CGImageDestinationAddImage(writer, context.makeImage()!, properties as CFDictionary)
            precondition(CGImageDestinationFinalize(writer))
            return url
        }
        let text = initial.text + "\n- [ ] Ready\n![source](https://example.com/pixel)\n<img src=\"untrusted\">"
        let tabular = "```tsv\n[A]\t<10\n[B]\tC:\\Docs\n```"
        let special = try StudioPublication(text: tabular + "\n![remote](https://example.com/pixel)", urls: [])
        precondition(special.markdown.hasPrefix(tabular) && !special.markdown.contains("![remote]"))
        let broken = try StudioPublication(text: "```tsv\n  ```\n![remote](https://example.com/pixel)\n```", urls: [])
        precondition(!broken.markdown.contains("![remote]"))
        let frozen = try StudioPublication(text: text, urls: urls)
        let folder = try frozen.exportMarkdown(to: root)
        let entries = try files.contentsOfDirectory(atPath: folder.path)
        precondition(Set(entries) == ["draft.md", "image-01.png", "image-02.png"])
        let result = try String(contentsOf: folder.appendingPathComponent("draft.md"), encoding: .utf8)
        precondition(frozen.markdown == result && result.hasSuffix("![1](image-01.png)\n\n![2](image-02.png)\n"))
        precondition(result.contains("- [ ] Ready") && !result.contains("![source]") && !result.contains("<img"))
        precondition(!result.contains("private-title") && !result.contains("excluded-secret") && !result.contains(first.uuidString))
        for (index, bytes) in frozen.images.enumerated() {
            let fileData = try Data(contentsOf: folder.appendingPathComponent(frozen.fileName(index)))
            let source = CGImageSourceCreateWithData(fileData as CFData, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            precondition(fileData == bytes && image.width == 24 + index && image.height == 20)
            precondition(fileData.range(of: Data("hidden-metadata".utf8)) == nil)
        }
        let pdf = try PDFDocument(data: frozen.pdf())!
        precondition(pdf.pageCount == 3 && pdf.page(at: 0)?.string?.contains("周五交付") == true)
        precondition(!pdf.string!.contains("excluded-secret") && !pdf.string!.contains("private-title"))
        let long = try StudioPublication(text: String(repeating: "中英混排 Content 💡\n", count: 180) + "FinalLine", urls: [])
        let pages = try PDFDocument(data: long.pdf())!
        precondition(pages.pageCount > 1 && pages.string?.contains("FinalLine") == true)
        let imageOnly = try StudioPublication(text: "", urls: urls)
        let pictures = try PDFDocument(data: imageOnly.pdf())!
        precondition(pictures.pageCount == 2)
        try files.removeItem(at: urls[0])
        precondition((try? StudioPublication(text: "x", urls: urls)) == nil)
        precondition((try? StudioPublication(text: "", urls: [])) == nil)
        print("Markdown references, filtered payload, immutable PNG snapshots, metadata stripping and paginated PDF passed.")

        guard let endpoint = ProcessInfo.processInfo.environment["TESS_TEST_TEXT_URL"] else { return }
        let address = try APIAddress(baseURL: endpoint, protocolKind: .openAI)
        precondition(APIAddress.isLoopback(address.base.host() ?? ""))
        let store = APIConfigurationStore(storageDirectory: root)
        var config = APIPreset.all.first { $0.id == "ollama" }!.configuration()
        config.baseURL = endpoint
        let service = TextService()
        let request = "请整理为一句话"
        config.modelID = "studio-check"
        let untested = try? await initial.refine(using: service, configuration: config, key: nil, request: request)
        precondition(untested == nil)
        func tested(_ model: String) -> APIConfiguration {
            config.modelID = model
            precondition(store.save(config))
            let saved = store.configurations[0]
            precondition(store.markTested(saved, result: TextResult(original: "x", output: "x", modelID: model)))
            return store.configurations[0]
        }
        let active = tested("studio-check")
        let refined = try await initial.refine(using: service, configuration: active, key: nil, request: request)
        precondition(refined == "周五交付，修复两项，保留 3,800 元。" && initial.text != refined)
        let tooLong = try? await initial.refine(using: service, configuration: active, key: nil, request: String(repeating: "x", count: 2001))
        precondition(tooLong == nil)
        let slow = tested("slow")
        let job = Task { try await initial.refine(using: service, configuration: slow, key: nil, request: request) }
        try await Task.sleep(for: .milliseconds(100))
        job.cancel()
        if case .success = await job.result { preconditionFailure("A cancelled request returned a proposal") }
        print("Explicit tested-service gate, text-only request, omitted private blocks and cancellation passed on loopback.")
    }
}
