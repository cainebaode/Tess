import AppKit
import ImageIO

@main @MainActor
struct FeedbackCheck {
  static func base(secret: CGFloat) -> CGImage {
    let ctx = CGContext(data: nil, width: 700, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 700, height: 450))
    ctx.setFillColor(red: secret, green: 0.24, blue: 0.4, alpha: 1)
    ctx.fill(CGRect(x: 135, y: 450 - 123, width: 81, height: 40))
    return ctx.makeImage()!
  }

  static func pixels(_ image: CGImage) -> [UInt8] {
    let n = image.width * 4
    let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: n,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Array(UnsafeRawBufferPointer(start: ctx.data!, count: n * image.height))
  }

  static func main() throws {
    let a = base(secret: 1), b = base(secret: 0)
    precondition(pixels(a) != pixels(b))
    var document = FeedbackDocument(size: CGSize(width: a.width, height: a.height))
    document.notes = [
      FeedbackNote(id: UUID(), area: CGRect(origin: CGPoint(x: 45, y: 70), size: .zero), text: "Rename the button"),
      FeedbackNote(id: UUID(), area: CGRect(x: 380, y: 170, width: 90, height: 40), text: "Align 3,800.00 on the decimal point.\n保留 12 月 18 日。"),
      FeedbackNote(id: UUID(), area: CGRect(origin: CGPoint(x: 665, y: 410), size: .zero), text: "Remove this row")
    ]
    let region = document.notes[1].id
    document.move(region, by: CGSize(width: 1000, height: -1000))
    precondition(document.notes[1].area == CGRect(x: 610, y: 0, width: 90, height: 40))
    document.move(region, by: CGSize(width: -230, height: 170))
    let crop = CGRect(x: 20, y: 30, width: 610, height: 330)
    precondition(document.affected(by: crop) == [2])
    document.applyCrop(crop)
    precondition(document.notes.count == 2 && document.notes[1].id == region)
    document.covers = [CGRect(x: 135, y: 83, width: 81, height: 40)]

    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("tess-feedback-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let store = FeedbackDraftStore(directory: temp.appendingPathComponent("Drafts"))
    let latest = temp.appendingPathComponent(UUID().uuidString + ".png")
    let bytes = try FeedbackOutput.png(a)
    try bytes.write(to: latest)
    document.source = .init(latest, frame: CGRect(x: 0, y: 0, width: 350, height: 225))
    precondition(document.source?.matches(latest) == true)
    let unrelated = temp.appendingPathComponent(UUID().uuidString + ".png")
    try bytes.write(to: unrelated)
    precondition(document.source?.matches(unrelated) == false, "Do not overwrite a different capture with the same pixels")
    let newer = try FeedbackOutput.png(b)
    try newer.write(to: latest)
    precondition(document.source?.matches(latest) == false, "Do not undo more recent edits")
    document.source?.saved(newer)
    precondition(document.source?.matches(latest) == true)
    let now = Date()
    try store.save(document, base: a, now: now)
    let (restored, image) = try store.restore(document.id, now: now.addingTimeInterval(86399))
    precondition(restored == document && image.width == a.width && pixels(image) == pixels(a))
    var unnumbered = document
    unnumbered.notes = []
    let safeA = try FeedbackOutput.redactedCrop(base: a, document: unnumbered)
    let safeB = try FeedbackOutput.redactedCrop(base: b, document: unnumbered)
    precondition(pixels(safeA) == pixels(safeB) && safeA.width == 610 && safeA.height == 330)
    let first = try FeedbackOutput.render(base: a, document: document, chinese: true)
    let other = try FeedbackOutput.render(base: b, document: document, chinese: true)
    precondition(pixels(first.annotated) == pixels(other.annotated) && pixels(first.complete) == pixels(other.complete),
                 "Covered source pixels must not influence either output")
    precondition(first.annotated.width == 610 && first.annotated.height == 330)
    precondition(first.complete.height > first.annotated.height && first.complete.width >= first.annotated.width)
    let bitmap = pixels(first.complete)
    let legend = bitmap.suffix((first.complete.height - first.annotated.height) * first.complete.width * 4)
    precondition(legend.enumerated().filter { $0.offset % 4 < 3 && $0.element < 100 }.count > 500,
                 "The combined PNG must contain caption pixels below the screenshot")
    let path = try first.export(to: temp)
    precondition(Set(try! FileManager.default.contentsOfDirectory(atPath: path.path)) == ["feedback.png", "feedback.md"])
    let md = try String(contentsOf: path.appendingPathComponent("feedback.md"), encoding: .utf8)
    precondition(md.contains("1. Rename") && md.contains("2. Align") && md.contains("保留 12 月 18 日") && !md.contains("Remove this row"))
    let png = CGImageSourceCreateWithURL(path.appendingPathComponent("feedback.png") as CFURL, nil)!
    precondition(CGImageSourceGetCount(png) == 1 && pixels(CGImageSourceCreateImageAtIndex(png, 0, nil)!) == pixels(first.annotated))
    precondition(try! store.list(now: now.addingTimeInterval(86400)).isEmpty)
    precondition(!FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(document.id.uuidString).path))
    try store.save(document, base: a)
    try store.clear(document.id)
    precondition(try! store.list().isEmpty)
    try store.save(document, base: a)
    let second = FeedbackDocument(size: CGSize(width: a.width, height: a.height))
    try store.save(second, base: b)
    precondition(try! store.list().count == 2)
    try store.clearAll()
    precondition(!FileManager.default.fileExists(atPath: store.directory.path))
    precondition(FileManager.default.fileExists(atPath: path.appendingPathComponent("feedback.md").path))
    print("Feedback checks passed: positions, affected crop, draft recovery, expiry, immediate deletion, flattened redaction, caption pixels, PNG/Markdown export.")
  }
}
