import AppKit
import ImageIO
import UniformTypeIdentifiers

@main @MainActor struct CaptureCheck {
    static func png(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func assertUnchanged(_ url: URL, _ expected: Data) throws {
        let current = try Data(contentsOf: url)
        precondition(current == expected, "Rejected replacement must leave the original bytes unchanged")
    }

    static func rgba(_ image: CGImage) -> Data {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }

    static func editingChecks() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let initial = CGRect(x: 100, y: 80, width: 300, height: 200)
        for handle in ScreenshotHandle.allCases {
            let resized = ScreenshotGeometry.resized(initial, handle: handle,
                translation: CGSize(width: 23, height: -17), within: bounds)
            precondition(resized.minX == (handle.anchor.x == 0 ? 123 : 100))
            precondition(resized.maxX == (handle.anchor.x == 1 ? 423 : 400))
            precondition(resized.minY == (handle.anchor.y == 0 ? 63 : 80))
            precondition(resized.maxY == (handle.anchor.y == 1 ? 263 : 280))
            for translation in [CGSize(width: -10_000, height: -10_000), CGSize(width: 10_000, height: 10_000)] {
                let clamped = ScreenshotGeometry.resized(initial, handle: handle, translation: translation, within: bounds)
                precondition(bounds.contains(clamped) && clamped.width >= 8 && clamped.height >= 8)
            }
        }
        let moved = ScreenshotGeometry.moved(initial, by: CGSize(width: -400, height: 1000), within: bounds)
        precondition(moved == CGRect(x: 0, y: 200, width: 300, height: 200), "Move must clamp without resizing")
        let anchor = CGPoint(x: 30, y: 30)
        for tool in [ScreenshotTool.arrow, .line] {
            for (pointer, expected) in [(CGPoint(x: 250, y: 44), CGPoint(x: 250, y: 30)),
                                        (CGPoint(x: 24, y: 280), CGPoint(x: 30, y: 280)),
                                        (CGPoint(x: 110, y: 90), CGPoint(x: 100, y: 100)),
                                        (CGPoint(x: 0, y: 68), CGPoint(x: 0, y: 60))] {
                precondition(ScreenshotGeometry.constrained(from: anchor, to: pointer, tool: tool, within: bounds) == expected)
            }
        }
        let square = ScreenshotGeometry.constrained(from: anchor, to: CGPoint(x: 325, y: 0), tool: .ellipse, within: bounds)
        precondition(square == CGPoint(x: 60, y: 0), "A constrained shape must remain square at the boundary")
        var history = ScreenshotHistory()
        history.setCrop(initial, original: initial)
        precondition(!history.canUndo)
        history.add(.arrow(anchor, CGPoint(x: 80, y: 80), 4, .green))
        history.setCrop(moved, original: initial)
        history.add(.text("V2", CGPoint(x: 70, y: 100), 16, .black))
        history.undo()
        precondition(history.crop == moved && history.marks.count == 1)
        history.undo()
        precondition(history.crop == nil && history.marks.count == 1)
        history.undo()
        precondition(history.marks.isEmpty && !history.canUndo && history.canRedo)
        history.redo(); history.redo(); history.redo()
        precondition(history.crop == moved && history.marks.count == 2 && !history.canRedo)
        history.undo()
        history.setCrop(moved, original: initial)
        precondition(history.canRedo, "A no-op drag must preserve redo")
        history.add(.stroke([anchor], 1.5, .blue))
        precondition(!history.canRedo, "A new mark invalidates the old redo branch")
        let sourceFrame = CGRect(x: 30, y: 45, width: 600, height: 400)
        let imageSize = CGSize(width: 1200, height: 800)
        let crop = CGRect(x: 45.25, y: 60.5, width: 120.25, height: 80.5)
        let pixels = ScreenshotGeometry.pixels(for: crop, in: sourceFrame, imageSize: imageSize)
        precondition(pixels == CGRect(x: 30, y: 31, width: 241, height: 161))
        let snapped = ScreenshotGeometry.frame(for: pixels, in: sourceFrame, imageSize: imageSize)
        precondition(ScreenshotGeometry.pixels(for: snapped, in: sourceFrame, imageSize: imageSize) == pixels)

        let fitted = CGRect(x: 25.375, y: 18.75, width: 417.3, height: 298.14)
        let fittedSize = CGSize(width: 1917, height: 1371)
        for x in stride(from: 0, through: 1780, by: 7) {
            let originalPixels = CGRect(x: x, y: x / 2, width: 97, height: 103)
            let displayed = ScreenshotGeometry.frame(for: originalPixels, in: fitted, imageSize: fittedSize)
            precondition(ScreenshotGeometry.pixels(for: displayed, in: fitted, imageSize: fittedSize) == originalPixels,
                         "A moved crop must not grow on a fractional display scale")
        }

        let data = png(width: 220, height: 160, red: 1, green: 1, blue: 1)
        let source = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
        let full = CGRect(x: 0, y: 0, width: 220, height: 160)
        let marks: [ScreenshotMark] = [
            .stroke([CGPoint(x: 30, y: 30), CGPoint(x: 180, y: 30)], 5, .red),
            .stroke([CGPoint(x: 40, y: 70), CGPoint(x: 70, y: 45), CGPoint(x: 95, y: 80)], 4, .green),
            .shape(.rectangle, CGRect(x: 120, y: 50, width: 60, height: 45), 3, .blue),
            .shape(.ellipse, CGRect(x: 50, y: 100, width: 40, height: 30), 3, .yellow),
            .text("Tess", CGPoint(x: 115, y: 110), 20, .black)
        ]
        let protectedRect = CGRect(x: 61, y: 45, width: 31, height: 14)
        let privacyMarks = marks + [.privacyCovers([protectedRect])]
        let resizedCrop = CGRect(x: 32, y: 25, width: 89, height: 60)
        let relative = protectedRect.offsetBy(dx: -resizedCrop.minX, dy: -resizedCrop.minY)
        for visible in [privacyMarks, privacyMarks.filter(\.protectsContent)] {
            let output = ScreenshotRenderer.render(source: source, pixels: resizedCrop, marks: visible)!
            let hidden = rgba(output.cropping(to: relative)!)
            precondition(hidden.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 },
                         "Copy, vision and OCR crops must all retain opaque privacy covers after switching panels")
        }
        let rendered = ScreenshotRenderer.render(source: source, pixels: full, marks: marks)!
        precondition(rgba(rendered) != rgba(source))
        for region in [CGRect(x: 20, y: 10, width: 170, height: 135), CGRect(x: 70, y: 25, width: 90, height: 100)] {
            let edited = ScreenshotRenderer.render(source: source, pixels: region, marks: marks)!
            precondition(edited.width == Int(region.width) && edited.height == Int(region.height))
            // Core Graphics may round an antialiased edge by one 8-bit color value when clipped.
            precondition(zip(rgba(edited), rgba(rendered.cropping(to: region)!)).allSatisfy { abs(Int($0) - Int($1)) <= 1 },
                         "Resizing must keep all annotations at their original image coordinates")
            let clean = ScreenshotRenderer.render(source: source, pixels: region, marks: [])!
            precondition(rgba(clean) == rgba(source.cropping(to: region)!), "OCR receives the unannotated crop")
        }
        let arrow = ScreenshotRenderer.render(source: source, pixels: full,
            marks: [.arrow(CGPoint(x: 30, y: 50), CGPoint(x: 150, y: 50), 4, .green)])!
        for point in [CGPoint(x: 150, y: 50), CGPoint(x: 132, y: 40), CGPoint(x: 132, y: 60)] {
            let pixel = rgba(arrow.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1)))!)
            precondition(pixel[1] > pixel[0] && pixel[1] > pixel[2], "Both arrow wings and tip must render")
        }
        precondition(ScreenshotRenderer.arrowPath(from: anchor, to: anchor, width: 4).isEmpty)
        let line = rendered.cropping(to: CGRect(x: 80, y: 30, width: 1, height: 1))!
        let linePixel = [UInt8](rgba(line))
        precondition(linePixel[0] > 200 && linePixel[1] < 60 && linePixel[2] < 70,
                     "A horizontal stroke must render at the intended top-left image position")
        let dot = ScreenshotRenderer.render(source: source, pixels: full,
            marks: [.stroke([CGPoint(x: 15, y: 15)], 5, .red)])!
        precondition(rgba(dot) != rgba(source), "A pen click produces a round dot")
        precondition(rgba(ScreenshotRenderer.render(source: source, pixels: full, marks: [])!) == rgba(source),
                     "Undoing all marks restores the original image")

        let context = CGContext(data: nil, width: 1200, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 360))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]
        NSAttributedString(string: "Tess screenshot 2026", attributes: attributes).draw(at: CGPoint(x: 45, y: 240))
        NSAttributedString(string: "截图文字提取测试", attributes: attributes).draw(at: CGPoint(x: 45, y: 120))
        NSGraphicsContext.restoreGraphicsState()
        let fixture = context.makeImage()!
        let recognized = try await ScreenshotTextRecognizer.recognize(fixture)
        precondition(recognized.contains("Tess screenshot 2026") && recognized.contains("截图文字提取测试"),
                     "Production Vision OCR must recognize the generated English and Chinese fixture")
        let blank = try await ScreenshotTextRecognizer.recognize(source)
        precondition(blank.isEmpty)
        let cancelled = Task { try await ScreenshotTextRecognizer.recognize(fixture) }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Cancelled OCR must not return a result") }
        catch is CancellationError { }
        print("Screenshot editing checks passed: crop/mark undo and redo, invalidated redo branch, arrow rendering, constrained geometry, bounded movement, eight resize handles, bounds/minimum size, Retina crop round-trip, fixed annotation coordinates through crop changes, horizontal line, freehand/dot rendering, clean OCR source, undo rendering, real bilingual Vision OCR, no-text result and cancellation.")
    }

    static func main() async throws {
        try await editingChecks()
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("Tess-capture-check-\(UUID().uuidString)", isDirectory: true)
        let captures = directory.appendingPathComponent("Captures", isDirectory: true)
        try manager.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let service = CaptureService(capturesDirectory: captures)
        let imageURL = captures.appendingPathComponent(UUID().uuidString + ".png")
        let original = png(width: 4, height: 3, red: 1, green: 0, blue: 0)
        let replacement = png(width: 4, height: 3, red: 0, green: 1, blue: 0)
        precondition(original != replacement)
        try original.write(to: imageURL)

        precondition(service.replaceImage(at: imageURL, pngData: replacement))
        precondition(service.lastError == nil)
        try assertUnchanged(imageURL, replacement)
        let reopened = CGImageSourceCreateWithURL(imageURL as CFURL, nil)!
        precondition(CGImageSourceGetType(reopened) as String? == UTType.png.identifier)
        let image = CGImageSourceCreateImageAtIndex(reopened, 0, nil)!
        precondition(image.width == 4 && image.height == 3)
        let decoded = CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 16,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        decoded.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 3))
        let pixels = decoded.data!.assumingMemoryBound(to: UInt8.self)
        for pixel in 0..<12 {
            let offset = pixel * 4
            precondition(pixels[offset] == 0 && pixels[offset + 1] == 255
                         && pixels[offset + 2] == 0 && pixels[offset + 3] == 255,
                         "Reopening must decode the edited green image, not the original red image")
        }
        let permissions = try manager.attributesOfItem(atPath: imageURL.path)[.posixPermissions] as? NSNumber
        precondition(permissions?.intValue == 0o600)

        for (width, height) in [(5, 3), (4, 4)] {
            let resized = png(width: width, height: height, red: 0, green: 0, blue: 1)
            precondition(!service.replaceImage(at: imageURL, pngData: resized))
            precondition(service.lastError != nil)
            try assertUnchanged(imageURL, replacement)
        }
        precondition(!service.replaceImage(at: imageURL, pngData: Data("damaged PNG fixture".utf8)))
        precondition(service.lastError != nil)
        try assertUnchanged(imageURL, replacement)

        let outside = directory.appendingPathComponent(UUID().uuidString + ".png")
        try original.write(to: outside)
        precondition(!service.replaceImage(at: outside, pngData: replacement))
        precondition(service.lastError != nil)
        try assertUnchanged(outside, original)
        try assertUnchanged(imageURL, replacement)

        let symbolicLink = captures.appendingPathComponent(UUID().uuidString + ".png")
        try manager.createSymbolicLink(at: symbolicLink, withDestinationURL: outside)
        precondition(!service.replaceImage(at: symbolicLink, pngData: replacement))
        precondition(service.lastError != nil)
        let metadata = try symbolicLink.resourceValues(forKeys: [.isSymbolicLinkKey])
        precondition(metadata.isSymbolicLink == true, "Rejected replacement must not replace the link itself")
        try assertUnchanged(outside, original)
        try assertUnchanged(imageURL, replacement)

        // A rejected edit must not prevent a subsequent valid edit from being saved.
        precondition(service.replaceImage(at: imageURL, pngData: original))
        precondition(service.lastError == nil)
        try assertUnchanged(imageURL, original)
        let resized = png(width: 8, height: 6, red: 0, green: 0, blue: 1)
        let resizedSource = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(resized as CFData, nil)!, 0, nil)!
        let selection = ScreenshotSelection(image: resizedSource, frame: CGRect(x: 10, y: 20, width: 4, height: 3),
                                            screenFrame: CGRect(x: 0, y: 0, width: 600, height: 400))
        precondition(!service.replaceImage(at: imageURL, pngData: replacement, selection: selection))
        try assertUnchanged(imageURL, original)
        precondition(service.replaceImage(at: imageURL, pngData: resized, selection: selection))
        try assertUnchanged(imageURL, resized)
        precondition(service.replaceImage(at: imageURL, pngData: resized), "A resized capture can be reopened and saved again")
        print("Capture checks passed against production CaptureService.replaceImage: same-size PNG replacement and decoded pixels, private file permissions, unrequested dimension changes/damaged data/outside files/symbolic links rejected, explicit crop dimensions validated, resized PNG saved and reopened. Generated images only; no screenshots, clipboard, save panel, permissions or desktop used.")
    }
}
