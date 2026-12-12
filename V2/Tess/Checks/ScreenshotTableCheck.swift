import AppKit

// From the repository root:
// xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos26.0 V2/Tess/{Sources/ScreenshotTable,Checks/ScreenshotTableCheck}.swift -o /private/tmp/tess-table-check && /private/tmp/tess-table-check
@main @MainActor
struct ScreenshotTableCheck {
  static let sample = [["Item", "Units", "Price"], ["Apple", "120", "18.95"], ["Orange", "300", "35.70"],
                       ["Banana", "450", "28.55"], ["Tomato", "510", "54.20"]]

  static func fixture(blank: Bool = false) -> CGImage {
    let w = 1200, h = 570
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    guard !blank else { return context.makeImage()! }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.setStrokeColor(CGColor(gray: 0.45, alpha: 1))
    context.setLineWidth(2)
    for (r, row) in sample.enumerated() {
      for (c, value) in row.enumerated() {
        let x = 30 + c * 380, y = h - 35 - (r + 1) * 100
        let cell = CGRect(x: x, y: y, width: 380, height: 100)
        if r == 0 { context.setFillColor(CGColor(gray: 0.9, alpha: 1)); context.fill(cell) }
        context.stroke(cell)
        NSAttributedString(string: value, attributes: [
          .font: NSFont.systemFont(ofSize: 39, weight: r == 0 ? .bold : .regular), .foregroundColor: NSColor.black
        ]).draw(at: CGPoint(x: x + 22, y: y + 28))
      }
    }
    return context.makeImage()!
  }

  static func main() async throws {
    let image = fixture()
    var grid = try await ScreenshotTable.recognize(image)
    precondition(grid.cells == sample, "Vision returned \(grid.cells)")
    grid.insert(.row, at: 2)
    grid.insert(.column, at: 1)
    precondition(grid[2, 1].isEmpty && grid[3, 2] == "300")
    grid[2, 1] = "校正后"
    precondition(grid.tsv.contains("\n\t校正后\t\t\n"))
    grid.remove(.row, at: 2)
    grid.remove(.column, at: 1)
    precondition(grid.cells == sample)
    let edited = try ScreenshotTable([
      ["=2+3", "+SUM(A1)", "-2+3", "@A1", "  =1", "＝1", "\u{FEFF}=A1"],
      ["-32.40", "-2,315.20", "+3%", "\t@A2", "x\ny", "", ""]
    ])
    precondition(edited.tsv == "'=2+3\t'+SUM(A1)\t'-2+3\t'@A1\t'=1\t'＝1\t'=A1\n-32.40\t-2,315.20\t+3%\t'@A2\tx y\t\t")
    precondition(ScreenshotTable.safeTSV(edited.tsv) == edited.tsv)
    precondition(ScreenshotTable.safeTSV("\t=1\r\n+2-3\t") == "\t'=1\n'+2-3\t")
    precondition((try? ScreenshotTable([["1"], []])) == nil)
    precondition((try? ScreenshotTable(Array(repeating: ["x"], count: ScreenshotTable.rowLimit + 1))) == nil)
    precondition((try? ScreenshotTable([Array(repeating: "x", count: ScreenshotTable.columnLimit + 1)])) == nil)
    do {
      _ = try await ScreenshotTable.recognize(fixture(blank: true))
      preconditionFailure("A blank image should not produce a table")
    } catch ScreenshotTable.Issue.noTable {}
    let pending = Task { try await ScreenshotTable.recognize(image) }
    pending.cancel()
    do {
      _ = try await pending.value
      preconditionFailure("Cancelled recognition returned late content")
    } catch is CancellationError {}
    print("Table checks passed: 15 Vision cells, edits, row and column changes, TSV safety, limits, blank image and cancellation.")
  }
}
