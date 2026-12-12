import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// All coordinates refer to the originally selected bitmap, measured from its top-left corner.
struct FeedbackNote: Identifiable, Equatable, Codable {
  let id: UUID
  var area: CGRect
  var text: String
}

struct FeedbackDocument: Equatable, Codable {
  // A restored draft may only update the exact capture it was created from.
  struct Source: Equatable, Codable {
    let name: String
    let frame: CGRect
    var digest: Data?

    init(_ url: URL, frame: CGRect) {
      self.name = url.lastPathComponent
      self.frame = frame
      self.digest = Self.digest(of: url)
    }

    private static func digest(of url: URL) -> Data? {
      guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            info.isRegularFile == true, info.isSymbolicLink != true,
            let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
      return Data(SHA256.hash(data: data))
    }

    func matches(_ url: URL) -> Bool {
      name == url.lastPathComponent && digest != nil && Self.digest(of: url) == digest
    }

    mutating func saved(_ data: Data) { digest = Data(SHA256.hash(data: data)) }
  }

  let id: UUID
  var source: Source?
  var crop: CGRect
  var notes: [FeedbackNote] = []
  var covers: [CGRect] = []

  init(size: CGSize) {
    id = UUID()
    crop = CGRect(origin: .zero, size: size)
  }

  func affected(by rect: CGRect) -> [Int] {
    notes.indices.filter {
      let a = notes[$0].area
      return a.minX < rect.minX || a.maxX > rect.maxX || a.minY < rect.minY || a.maxY > rect.maxY
    }
  }

  mutating func applyCrop(_ rect: CGRect) {
    let excluded = Set(affected(by: rect))
    notes = notes.enumerated().filter { !excluded.contains($0.offset) }.map(\.element)
    crop = rect
  }

  mutating func move(_ id: UUID, by delta: CGSize) {
    guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
    let old = notes[i].area
    let x = min(max(old.minX + delta.width, crop.minX), crop.maxX - old.width)
    let y = min(max(old.minY + delta.height, crop.minY), crop.maxY - old.height)
    notes[i].area.origin = CGPoint(x: x, y: y)
  }

  var readyToExport: Bool {
    !notes.isEmpty && notes.allSatisfy { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  func markdown(chinese: Bool) -> String {
    let title = chinese ? "截图反馈" : "Screenshot feedback"
    let list = notes.enumerated().map { index, note in
      // Preserve literal user text, including Markdown links, fences and embedded newlines.
      let literal = note.text.components(separatedBy: .newlines).map { line in
        line.reduce(into: "") { result, ch in
          if "\\`*_{}[]<>()#+-.!|~>&".contains(ch) { result.append("\\") }
          result.append(ch)
        }
      }.joined(separator: "  \n   ")
      return "\(index + 1). \(literal)"
    }.joined(separator: "\n")
    return "# \(title)\n\n![\(title)](feedback.png)\n\n\(list)\n"
  }
}

struct FeedbackDraftStore {
  struct Snapshot: Codable {
    let updated: Date
    let document: FeedbackDocument
  }
  let directory: URL
  static let lifetime: TimeInterval = 24 * 60 * 60

  private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

  func save(_ document: FeedbackDocument, base: CGImage, now: Date = .now) throws {
    let manager = FileManager.default
    let path = folder(document.id)
    try manager.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let png = path.appendingPathComponent("selection.png")
    if !manager.fileExists(atPath: png.path) {
      let data = try FeedbackOutput.png(base)
      try data.write(to: png, options: .atomic)
      try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: png.path)
    }
    let json = path.appendingPathComponent("notes.json")
    let data = try JSONEncoder().encode(Snapshot(updated: now, document: document))
    try data.write(to: json, options: .atomic)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: json.path)
  }

  func list(now: Date = .now) throws -> [Snapshot] {
    let manager = FileManager.default
    guard manager.fileExists(atPath: directory.path) else { return [] }
    let cutoff = now.addingTimeInterval(-Self.lifetime)
    var drafts: [Snapshot] = []
    for path in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .isSymbolicLinkKey]) {
      guard let id = UUID(uuidString: path.lastPathComponent) else { continue }
      let metadata = try path.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .isSymbolicLinkKey])
      guard metadata.isDirectory == true, metadata.isSymbolicLink != true else { continue }
      let json = path.appendingPathComponent("notes.json")
      guard let data = try? Data(contentsOf: json), let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.document.id == id else {
        if let modified = metadata.contentModificationDate, modified <= cutoff { try clear(id) }
        continue
      }
      if snapshot.updated <= cutoff { try clear(id) }
      else { drafts.append(snapshot) }
    }
    return drafts.sorted { $0.updated > $1.updated }
  }

  func restore(_ id: UUID, now: Date = .now) throws -> (FeedbackDocument, CGImage) {
    guard let snapshot = try list(now: now).first(where: { $0.document.id == id }),
          let source = CGImageSourceCreateWithURL(folder(id).appendingPathComponent("selection.png") as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
    let crop = snapshot.document.crop
    guard crop.width >= 1, crop.height >= 1,
          CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(crop) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return (snapshot.document, image)
  }

  func clearAll() throws {
    if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
  }

  func clear(_ id: UUID) throws {
    let path = folder(id)
    if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
  }
}

struct FeedbackOutput {
  let annotated: CGImage
  let complete: CGImage
  let markdown: String

  static func png(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
  }

  /// The preview owns these two final flattened images. Export uses those same pixels.
  func export(to parent: URL) throws -> URL {
    let manager = FileManager.default
    let token = UUID().uuidString
    let staging = parent.appendingPathComponent(".Tess-\(token)", isDirectory: true)
    let destination = parent.appendingPathComponent("Tess-Feedback-\(token.prefix(8))", isDirectory: true)
    try manager.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { if manager.fileExists(atPath: staging.path) { try? manager.removeItem(at: staging) } }
    try Self.png(annotated).write(to: staging.appendingPathComponent("feedback.png"))
    try Data(markdown.utf8).write(to: staging.appendingPathComponent("feedback.md"))
    try manager.moveItem(at: staging, to: destination)
    return destination
  }

  static func redactedCrop(base: CGImage, document: FeedbackDocument) throws -> CGImage {
    guard let crop = base.cropping(to: document.crop) else { throw CocoaError(.fileReadCorruptFile) }
    guard !document.covers.isEmpty else { return crop }
    // Flatten at source resolution before resizing so interpolation cannot blend private pixels into the border.
    let opaque = try context(width: crop.width, height: crop.height)
    opaque.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    opaque.setFillColor(CGColor(gray: 0, alpha: 1))
    for rect in document.covers {
      let local = CGRect(x: rect.minX - document.crop.minX, y: document.crop.maxY - rect.maxY,
                         width: rect.width, height: rect.height)
      opaque.fill(local.integral)
    }
    guard let redacted = opaque.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return redacted
  }

  @MainActor static func render(base: CGImage, document: FeedbackDocument, chinese: Bool) throws -> Self {
    guard document.readyToExport else { throw CocoaError(.validationMissingMandatoryProperty) }
    let crop = try redactedCrop(base: base, document: document)
    let maxSide = CGFloat(max(crop.width, crop.height))
    let scale = min(1, 4096 / maxSide)
    let w = max(1, Int((CGFloat(crop.width) * scale).rounded()))
    let h = max(1, Int((CGFloat(crop.height) * scale).rounded()))
    let context = try context(width: w, height: h)
    let bounds = CGRect(x: 0, y: 0, width: w, height: h)
    context.draw(crop, in: bounds)
    let sx = bounds.width / document.crop.width, sy = bounds.height / document.crop.height
    func local(_ rect: CGRect) -> CGRect {
      CGRect(x: (rect.minX - document.crop.minX) * sx, y: (document.crop.maxY - rect.maxY) * sy,
             width: rect.width * sx, height: rect.height * sy)
    }

    let radius = min(min(bounds.width, bounds.height) / 2, max(11, min(35, bounds.width / 65)))
    let accent = NSColor(srgbRed: 0.025, green: 0.34, blue: 0.25, alpha: 1)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for (index, note) in document.notes.enumerated() {
      let rect = local(note.area)
      let line = max(1, radius * 0.11)
      if !rect.isEmpty {
        context.setStrokeColor(NSColor.white.cgColor); context.setLineWidth(line * 2.4); context.stroke(rect)
        context.setStrokeColor(accent.cgColor); context.setLineWidth(line); context.stroke(rect)
      }
      let center = CGPoint(x: min(max(radius, rect.minX), bounds.maxX - radius),
                           y: min(max(radius, rect.maxY), bounds.maxY - radius))
      let badge = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
      context.setFillColor(accent.cgColor); context.fillEllipse(in: badge)
      context.setStrokeColor(NSColor.white.cgColor); context.setLineWidth(line); context.strokeEllipse(in: badge.insetBy(dx: line/2, dy: line/2))
      let number = "\(index + 1)"
      let fontSize = radius * min(1.25, 2.6 / CGFloat(number.count))
      let string = NSAttributedString(string: number, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                                                                    .foregroundColor: NSColor.white])
      string.draw(at: CGPoint(x: center.x - string.size().width / 2, y: center.y - string.size().height / 2))
    }
    guard let marked = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }

    let width = max(w, 650)
    let fontSize = max(19, min(48, CGFloat(width) / 50))
    let pad = ceil(fontSize * 0.9), numberWidth = max(fontSize * 2.1, CGFloat(String(document.notes.count).count) * fontSize)
    let textWidth = CGFloat(width) - 2 * pad - numberWidth
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byWordWrapping
    let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    let strings = document.notes.map {
      NSAttributedString(string: $0.text, attributes: [.font: NSFont.systemFont(ofSize: fontSize),
                                                       .foregroundColor: NSColor.black, .paragraphStyle: style])
    }
    let heights = strings.map { ceil($0.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude), options: options).height) + 2 }
    let footer = 2 * pad + heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * pad
    guard footer.isFinite, footer < 100_000 else { throw CocoaError(.fileWriteOutOfSpace) }
    let height = h + Int(ceil(footer))
    let full = try Self.context(width: width, height: height)
    full.setFillColor(CGColor(gray: 1, alpha: 1)); full.fill(CGRect(x: 0, y: 0, width: width, height: height))
    full.draw(marked, in: bounds.offsetBy(dx: (CGFloat(width) - bounds.width) / 2, dy: CGFloat(height - h)))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: full, flipped: false)
    var y = CGFloat(height - h) - pad
    for i in strings.indices {
      let n = NSAttributedString(string: "\(i + 1).", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                                                                 .foregroundColor: accent])
      n.draw(at: CGPoint(x: pad, y: y - n.size().height))
      y -= heights[i]
      strings[i].draw(with: CGRect(x: pad + numberWidth, y: y, width: textWidth, height: heights[i]), options: options)
      y -= pad
    }
    guard let complete = full.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return Self(annotated: marked, complete: complete, markdown: document.markdown(chinese: chinese))
  }

  private static func context(width: Int, height: Int) throws -> CGContext {
    guard width > 0, height > 0, height <= 48_000_000 / width,
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileWriteOutOfSpace) }
    return ctx
  }
}
