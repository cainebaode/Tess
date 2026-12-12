import SwiftUI
import Vision

/// A single, editable rectangular table. Never copy a recognized formula as executable spreadsheet input.
struct ScreenshotTable: Equatable, Sendable {
  static let rowLimit = 100
  static let columnLimit = 26
  enum Issue: Error { case noTable, complex, tooLarge }
  private(set) var cells: [[String]]
  var rowCount: Int { cells.count }
  var columnCount: Int { cells[0].count }

  init(_ rows: [[String]]) throws {
    guard let first = rows.first, !first.isEmpty, rows.allSatisfy({ $0.count == first.count }) else { throw Issue.complex }
    guard rows.count <= Self.rowLimit, first.count <= Self.columnLimit else { throw Issue.tooLarge }
    cells = rows
  }

  static func recognize(_ image: CGImage) async throws -> Self {
    try Task.checkCancellation()
    var request = RecognizeDocumentsRequest()
    request.barcodeDetectionOptions.enabled = false
    request.textRecognitionOptions.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"].map { Locale.Language(identifier: $0) }
    request.textRecognitionOptions.automaticallyDetectLanguage = true
    request.textRecognitionOptions.useLanguageCorrection = false
    let documents = try await request.perform(on: image)
    try Task.checkCancellation()
    let tables = documents.flatMap { $0.document.tables }
    guard let table = tables.first else { throw Issue.noTable }
    let height = table.rows.count, width = table.columns.count
    guard tables.count == 1, height >= 2, width >= 2 else { throw Issue.complex }
    guard height <= rowLimit, width <= columnLimit else { throw Issue.tooLarge }
    var rows = Array(repeating: Array(repeating: "", count: width), count: height)
    for row in table.rows {
      try Task.checkCancellation()
      for cell in row {
        let r = cell.rowRange.lowerBound, c = cell.columnRange.lowerBound
        guard cell.rowRange.upperBound == r, cell.columnRange.upperBound == c,
              rows.indices.contains(r), rows[r].indices.contains(c) else { throw Issue.complex }
        rows[r][c] = singleLine(cell.content.text.transcript)
      }
    }
    guard rows.contains(where: { $0.contains { !$0.isEmpty } }) else { throw Issue.noTable }
    return try Self(rows)
  }

  enum Axis { case row, column }

  mutating func insert(_ axis: Axis, at index: Int) {
    switch axis {
    case .row:
      guard rowCount < Self.rowLimit, (0...rowCount).contains(index) else { return }
      cells.insert(Array(repeating: "", count: columnCount), at: index)
    case .column:
      guard columnCount < Self.columnLimit, (0...columnCount).contains(index) else { return }
      for r in cells.indices { cells[r].insert("", at: index) }
    }
  }

  mutating func remove(_ axis: Axis, at index: Int) {
    switch axis {
    case .row:
      guard rowCount > 1, cells.indices.contains(index) else { return }
      cells.remove(at: index)
    case .column:
      guard columnCount > 1, cells[0].indices.contains(index) else { return }
      for r in cells.indices { cells[r].remove(at: index) }
    }
  }

  subscript(row: Int, column: Int) -> String {
    get {
      guard cells.indices.contains(row), cells[row].indices.contains(column) else { return "" }
      return cells[row][column]
    }
    set {
      guard cells.indices.contains(row), cells[row].indices.contains(column) else { return }
      cells[row][column] = newValue
    }
  }

  private static func singleLine(_ value: String) -> String {
    let single = value.split(omittingEmptySubsequences: false) { character in
      character.isNewline || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }.joined(separator: " ")
    return single.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
  }

  private static func safeCell(_ raw: String) -> String {
    let value = singleLine(raw)
    guard let first = value.unicodeScalars.first, "=+-@＝＋－＠\"".unicodeScalars.contains(first) else { return value }
    if (first == "-" || first == "+"),
       value.range(of: #"^[+-](?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]+)?%?$"#, options: .regularExpression) != nil {
      return value
    }
    return "'" + value
  }

  static func safeTSV(_ text: String) -> String {
    text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
      line.split(separator: "\t", omittingEmptySubsequences: false).map { safeCell(String($0)) }.joined(separator: "\t")
    }.joined(separator: "\n")
  }

  var tsv: String { cells.map { $0.map(Self.safeCell).joined(separator: "\t") }.joined(separator: "\n") }
}

@MainActor
struct ScreenshotTablePanel: View {
  let image: CGImage
  @Binding var grid: ScreenshotTable?
  let tr: (String, String) -> String
  let copy: (String) -> Bool
  let add: (String) -> String?
  @State private var retry = 0
  @State private var failure: String?
  @State private var notice: String?
  @State private var previous: ScreenshotTable?
  @State private var zoom = 1.0

  var body: some View {
    GeometryReader { pane in
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Label(tr("对照原图", "Compare with capture"), systemImage: "photo").font(.headline)
          Spacer()
          Text(tr("仅在本机识别", "On-device OCR")).font(.caption).foregroundStyle(.secondary)
          Button { zoom = zoom == 1 ? 3 : 1 } label: {
            Image(systemName: zoom == 1 ? "plus.magnifyingglass" : "minus.magnifyingglass")
          }.help(tr("缩放原图", "Zoom image"))
          Slider(value: $zoom, in: 1...6).frame(width: 96).accessibilityLabel(tr("原图缩放", "Image zoom"))
        }
        source.frame(height: max(56, min(220, pane.size.height * 0.31)))
        if let grid {
          controls(grid)
          editor(grid, availableWidth: pane.size.width)
          footer(grid)
        } else if let failure {
          Spacer()
          Text(failure).fixedSize(horizontal: false, vertical: true)
          Button(tr("重新识别", "Try again")) { self.failure = nil; retry += 1 }
          Spacer()
        } else {
          Spacer()
          HStack { ProgressView().controlSize(.small); Text(tr("正在本机识别行列…", "Reading rows and columns…")) }
          Spacer()
        }
      }.buttonStyle(.bordered).controlSize(.small)
    }
    .task(id: retry) {
      guard grid == nil else { return }
      do {
        let table = try await ScreenshotTable.recognize(image)
        try Task.checkCancellation()
        grid = table
      } catch {
        guard !Task.isCancelled else { return }
        switch error as? ScreenshotTable.Issue {
        case .tooLarge:
          failure = tr("当前支持 100 行、26 列以内的表格。按 Esc 返回，分段框选。", "Tables can have up to 100 rows and 26 columns. Press Esc and select a smaller area.")
        case .noTable, .complex:
          failure = tr("未找到单个规则表格。按 Esc 返回，框选至少两行两列、无合并单元格的表格。", "Press Esc and select one regular table with at least two rows and columns and no merged cells.")
        case nil:
          failure = tr("未能识别表格。可重试或按 Esc 返回截图。", "Could not read this table. Try again or press Esc to return.")
        }
      }
    }
  }

  private var source: some View {
    GeometryReader { box in
      let factor = min(box.size.width / CGFloat(image.width), box.size.height / CGFloat(image.height)) * zoom
      ScrollView([.horizontal, .vertical]) {
        Image(decorative: image, scale: 1).resizable().interpolation(.high)
          .frame(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
          .frame(minWidth: box.size.width, minHeight: box.size.height)
      }
    }.background(.black.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
      .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  private func controls(_ table: ScreenshotTable) -> some View {
    HStack {
      Text(tr("\(table.rowCount) 行 × \(table.columnCount) 列", "\(table.rowCount) rows × \(table.columnCount) columns"))
        .font(.headline).monospacedDigit()
      Spacer()
      if let previous {
        Button { grid = previous; self.previous = nil; notice = nil } label: {
          Label(tr("撤销行列变更", "Undo structure change"), systemImage: "arrow.uturn.backward")
        }
      }
      Button(tr("添加行", "Add row")) { change { $0.insert(.row, at: table.rowCount) } }
        .disabled(table.rowCount >= ScreenshotTable.rowLimit)
      Button(tr("添加列", "Add column")) { change { $0.insert(.column, at: table.columnCount) } }
        .disabled(table.columnCount >= ScreenshotTable.columnLimit)
    }
  }

  private func change(_ edit: (inout ScreenshotTable) -> Void) {
    guard var table = grid else { return }
    previous = table
    edit(&table)
    grid = table
    notice = nil
  }

  private func header(_ axis: ScreenshotTable.Axis, _ index: Int, count: Int, width: CGFloat) -> some View {
    let row = axis == .row
    let title = row ? String(index + 1) : String(UnicodeScalar(65 + index)!)
    let name = row ? tr("第 \(title) 行", "Row \(title)") : tr("\(title) 列", "Column \(title)")
    return Menu {
      Button(row ? tr("在上方插入行", "Insert row above") : tr("在左侧插入列", "Insert column before")) {
        change { $0.insert(axis, at: index) }
      }.disabled(count >= (row ? ScreenshotTable.rowLimit : ScreenshotTable.columnLimit))
      Button(row ? tr("删除此行", "Delete row") : tr("删除此列", "Delete column"), role: .destructive) {
        change { $0.remove(axis, at: index) }
      }.disabled(count <= 1)
    } label: {
      Text(title).font(.system(.callout, design: .monospaced)).bold()
    }.menuStyle(.borderlessButton).accessibilityLabel(name)
      .frame(width: width, height: 30).padding(.horizontal, 6)
      .background(Color.accentColor.opacity(0.09))
  }

  private func editor(_ table: ScreenshotTable, availableWidth: CGFloat) -> some View {
    // Match header and cell padding. A larger table scrolls instead of shrinking the text.
    let width = max(116, floor((availableWidth - 58) / CGFloat(table.columnCount)) - 13)
    return ScrollView([.horizontal, .vertical]) {
      LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
        Section {
          ForEach(0..<table.rowCount, id: \.self) { row in
            HStack(spacing: 1) {
              header(.row, row, count: table.rowCount, width: 46)
              ForEach(0..<table.columnCount, id: \.self) { column in
                TextField("", text: Binding(get: { grid?[row, column] ?? "" }, set: { value in
                  grid?[row, column] = value; previous = nil; notice = nil
                })).textFieldStyle(.plain).font(.body.monospacedDigit())
                  .accessibilityLabel(tr("第 \(row + 1) 行第 \(column + 1) 列", "Row \(row + 1), column \(column + 1)"))
                  .frame(width: width, height: 30).padding(.horizontal, 6)
                  .background(row.isMultiple(of: 2) ? Color.primary.opacity(0.035) : Color.clear)
              }
            }
          }
        } header: {
          HStack(spacing: 1) {
            Image(systemName: "tablecells").frame(width: 58, height: 30)
            ForEach(0..<table.columnCount, id: \.self) { header(.column, $0, count: table.columnCount, width: width) }
          }.background(Color(nsColor: .controlBackgroundColor))
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
  }

  private func footer(_ table: ScreenshotTable) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(tr("点格子改字，点行号或列名调整结构。核对小数点、负号和空格。公式按文本处理。",
              "Edit cells directly. Click a header to insert or delete. Check decimals, signs and gaps. Formulas are treated as text."))
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        if let notice { Text(notice).font(.callout).textSelection(.enabled) }
        Spacer(minLength: 0)
        Button(tr("加入工作台", "Add to Studio")) { notice = add(table.tsv) }
        Button(tr("复制表格", "Copy table")) {
          notice = copy(table.tsv) ? tr("已复制，可粘贴到 Numbers 或 Excel。", "Copied. Paste in Numbers or Excel.")
                                   : tr("复制失败，请重试。", "Could not copy. Try again.")
        }.buttonStyle(.borderedProminent)
          .help(tr("复制为制表符分隔的文本", "Copy tab-separated values"))
      }.controlSize(.regular).disabled(!table.cells.joined().contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }
  }
}
