import AppKit
import Vision

enum ScreenshotTool: CaseIterable {
  case move, rectangle, ellipse, arrow, line, pen, text

  var label: (zh: String, en: String, symbol: String, key: Character) {
    switch self {
    case .move: ("移动选区", "Move selection", "arrow.up.and.down.and.arrow.left.and.right", "v")
    case .rectangle: ("方框", "Box", "rectangle", "r")
    case .ellipse: ("圆圈", "Ellipse", "circle", "o")
    case .arrow: ("箭头", "Arrow", "arrow.up.right", "a")
    case .line: ("直线", "Line", "line.diagonal", "l")
    case .pen: ("画笔", "Pen", "pencil.tip", "p")
    case .text: ("文字", "Text", "textformat", "t")
    }
  }
}

enum ScreenshotInk: CaseIterable {
  case red, yellow, green, blue, black, white

  var color: NSColor {
    switch self {
    case .red: NSColor(srgbRed: 0.9, green: 0.12, blue: 0.16, alpha: 1)
    case .yellow: NSColor(srgbRed: 1, green: 0.75, blue: 0, alpha: 1)
    case .green: NSColor(srgbRed: 0.12, green: 0.65, blue: 0.3, alpha: 1)
    case .blue: NSColor(srgbRed: 0.1, green: 0.4, blue: 0.95, alpha: 1)
    case .black: .black
    case .white: .white
    }
  }

  var name: (String, String) {
    switch self {
    case .red: ("红色", "Red")
    case .yellow: ("黄色", "Yellow")
    case .green: ("绿色", "Green")
    case .blue: ("蓝色", "Blue")
    case .black: ("黑色", "Black")
    case .white: ("白色", "White")
    }
  }
}

enum ScreenshotMark {
  case shape(ScreenshotTool, CGRect, CGFloat, ScreenshotInk)
  case arrow(CGPoint, CGPoint, CGFloat, ScreenshotInk)
  case stroke([CGPoint], CGFloat, ScreenshotInk)
  case text(String, CGPoint, CGFloat, ScreenshotInk)
  case privacyCovers([CGRect])

  var protectsContent: Bool {
    if case .privacyCovers = self { return true }
    return false
  }
}

// History stores edit operations, never bitmap snapshots. A drag contributes only one entry.
struct ScreenshotHistory {
  private enum Edit {
    case mark(ScreenshotMark)
    case crop(CGRect?, CGRect)
  }

  private var past: [Edit] = []
  private var future: [Edit] = []
  private(set) var marks: [ScreenshotMark] = []
  private(set) var crop: CGRect?
  var canUndo: Bool { !past.isEmpty }
  var canRedo: Bool { !future.isEmpty }

  mutating func add(_ mark: ScreenshotMark) { apply(.mark(mark)); future.removeAll() }

  mutating func setCrop(_ frame: CGRect, original: CGRect) {
    guard frame != (crop ?? original) else { return }
    apply(.crop(crop, frame))
    future.removeAll()
  }

  private mutating func apply(_ edit: Edit) {
    switch edit {
    case .mark(let mark): marks.append(mark)
    case .crop(_, let frame): crop = frame
    }
    past.append(edit)
  }

  mutating func undo() {
    guard let edit = past.popLast() else { return }
    switch edit {
    case .mark: marks.removeLast()
    case .crop(let previous, _): crop = previous
    }
    future.append(edit)
  }

  mutating func redo() {
    if let edit = future.popLast() { apply(edit) }
  }
}

enum ScreenshotHandle: CaseIterable {
  case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

  var anchor: CGPoint {
    switch self {
    case .topLeft: CGPoint(x: 0, y: 0)
    case .top: CGPoint(x: 0.5, y: 0)
    case .topRight: CGPoint(x: 1, y: 0)
    case .right: CGPoint(x: 1, y: 0.5)
    case .bottomRight: CGPoint(x: 1, y: 1)
    case .bottom: CGPoint(x: 0.5, y: 1)
    case .bottomLeft: CGPoint(x: 0, y: 1)
    case .left: CGPoint(x: 0, y: 0.5)
    }
  }

  var cursor: NSCursor {
    let position: NSCursor.FrameResizePosition
    switch self {
    case .topLeft: position = .topLeft
    case .top: position = .top
    case .topRight: position = .topRight
    case .right: position = .right
    case .bottomRight: position = .bottomRight
    case .bottom: position = .bottom
    case .bottomLeft: position = .bottomLeft
    case .left: position = .left
    }
    return .frameResize(position: position, directions: .all)
  }
}

enum ScreenshotGeometry {
  static func moved(_ rect: CGRect, by translation: CGSize, within bounds: CGRect) -> CGRect {
    CGRect(x: min(max(bounds.minX, rect.minX + translation.width), bounds.maxX - rect.width),
           y: min(max(bounds.minY, rect.minY + translation.height), bounds.maxY - rect.height),
           width: rect.width, height: rect.height)
  }

  static func constrained(from start: CGPoint, to end: CGPoint, tool: ScreenshotTool, within bounds: CGRect) -> CGPoint {
    let dx = end.x - start.x, dy = end.y - start.y
    let xRoom = dx < 0 ? start.x - bounds.minX : bounds.maxX - start.x
    let yRoom = dy < 0 ? start.y - bounds.minY : bounds.maxY - start.y
    let length: CGFloat
    if tool == .line || tool == .arrow {
      // The nearest of eight directions, with exact horizontal and vertical coordinates.
      if abs(dy) < abs(dx) * tan(.pi / 8) { return CGPoint(x: end.x, y: start.y) }
      if abs(dx) < abs(dy) * tan(.pi / 8) { return CGPoint(x: start.x, y: end.y) }
      length = (abs(dx) + abs(dy)) / 2
    } else {
      length = max(abs(dx), abs(dy))
    }
    let side = min(length, xRoom, yRoom)
    return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
  }

  static func resized(_ rect: CGRect, handle: ScreenshotHandle, translation: CGSize, within bounds: CGRect) -> CGRect {
    var left = rect.minX, right = rect.maxX, top = rect.minY, bottom = rect.maxY
    let minimumWidth = min(8, rect.width), minimumHeight = min(8, rect.height)
    if handle.anchor.x == 0 { left = min(max(bounds.minX, left + translation.width), right - minimumWidth) }
    if handle.anchor.x == 1 { right = max(min(bounds.maxX, right + translation.width), left + minimumWidth) }
    if handle.anchor.y == 0 { top = min(max(bounds.minY, top + translation.height), bottom - minimumHeight) }
    if handle.anchor.y == 1 { bottom = max(min(bounds.maxY, bottom + translation.height), top + minimumHeight) }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  // All annotation coordinates stay in the original image, even when the crop changes.
  static func pixels(for rect: CGRect, in frame: CGRect, imageSize: CGSize) -> CGRect {
    let scaleX = imageSize.width / frame.width, scaleY = imageSize.height / frame.height
    // Undo tiny floating-point errors introduced by fit-to-screen display of a reopened image.
    func stable(_ value: CGFloat) -> CGFloat { abs(value - value.rounded()) < 1e-7 ? value.rounded() : value }
    let x = floor(stable((rect.minX - frame.minX) * scaleX))
    let y = floor(stable((rect.minY - frame.minY) * scaleY))
    let maxX = ceil(stable((rect.maxX - frame.minX) * scaleX))
    let maxY = ceil(stable((rect.maxY - frame.minY) * scaleY))
    return CGRect(x: x, y: y, width: maxX - x, height: maxY - y)
      .intersection(CGRect(origin: .zero, size: imageSize))
  }

  static func frame(for pixels: CGRect, in frame: CGRect, imageSize: CGSize) -> CGRect {
    let scaleX = frame.width / imageSize.width, scaleY = frame.height / imageSize.height
    return CGRect(x: frame.minX + pixels.minX * scaleX, y: frame.minY + pixels.minY * scaleY,
                  width: pixels.width * scaleX, height: pixels.height * scaleY)
  }
}

enum ScreenshotRenderer {
  static func arrowPath(from start: CGPoint, to end: CGPoint, width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let length = hypot(end.x - start.x, end.y - start.y)
    guard length > 0 else { return path }
    let dx = (end.x - start.x) / length, dy = (end.y - start.y) / length
    let head = min(width * 4.5, length * 0.45)
    path.move(to: start); path.addLine(to: end)
    for direction: CGFloat in [-1, 1] {
      path.move(to: end)
      path.addLine(to: CGPoint(x: end.x - dx * head + dy * head * 0.55 * direction,
                               y: end.y - dy * head - dx * head * 0.55 * direction))
    }
    return path
  }

  static func strokePath(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    guard let first = points.first else { return path }
    path.move(to: first)
    if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
    for index in 1..<points.count {
      let previous = points[index - 1], current = points[index]
      path.addQuadCurve(to: CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2),
                        control: previous)
    }
    if let last = points.last { path.addLine(to: last) }
    return path
  }

  @MainActor
  static func render(source: CGImage, pixels: CGRect, marks: [ScreenshotMark]) -> CGImage? {
    guard let cropped = source.cropping(to: pixels) else { return nil }
    guard !marks.isEmpty else { return cropped }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: cropped.width, height: cropped.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
    context.translateBy(x: -pixels.minX, y: pixels.maxY - CGFloat(source.height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let height = CGFloat(source.height)
    func drawStroke(_ path: CGPath, _ width: CGFloat, _ ink: ScreenshotInk) {
      context.saveGState()
      context.translateBy(x: 0, y: height); context.scaleBy(x: 1, y: -1)
      context.setStrokeColor(ink.color.cgColor); context.setLineWidth(width)
      context.setLineCap(.round); context.setLineJoin(.round)
      context.addPath(path); context.strokePath()
      context.restoreGState()
    }
    for mark in marks {
      switch mark {
      case .privacyCovers(let covers):
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for rect in covers {
          context.fill(CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height).integral)
        }
      case .shape(let tool, let rect, let width, let ink):
        context.setStrokeColor(ink.color.cgColor); context.setLineWidth(width)
        let bounds = CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        if tool == .rectangle { context.stroke(bounds) } else { context.strokeEllipse(in: bounds) }
      case .arrow(let start, let end, let width, let ink):
        drawStroke(arrowPath(from: start, to: end, width: width), width, ink)
      case .stroke(let points, let width, let ink):
        drawStroke(strokePath(points), width, ink)
      case .text(let value, let point, let size, let ink):
        let string = NSAttributedString(string: value, attributes: [
          .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: ink.color
        ])
        let width = max(1, CGFloat(source.width) - point.x)
        let textHeight = min(height - point.y,
          ceil(string.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).height))
        string.draw(in: CGRect(x: point.x, y: height - point.y - textHeight, width: width, height: textHeight))
      }
    }
    return context.makeImage()
  }
}

enum ScreenshotTextRecognizer {
  static func recognize(_ image: CGImage) async throws -> String {
    let work = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
      request.usesLanguageCorrection = true
      request.automaticallyDetectsLanguage = true
      try VNImageRequestHandler(cgImage: image).perform([request])
      try Task.checkCancellation()
      return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
  }
}
