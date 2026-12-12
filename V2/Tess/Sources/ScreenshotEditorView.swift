import AppKit
import ImageIO
import SwiftUI

@MainActor
struct ScreenshotEditorView: View {
  let app: AppModel
  let imageURL: URL
  let onComplete: () -> Void
  let onCancel: () -> Void
  let selectionRect: CGRect
  let screenSize: CGSize
  let background: CGImage?

  private var canvasRect: CGRect { liveFrame ?? history.crop ?? selectionRect }
  private var canvasSize: CGSize { canvasRect.size }
  private var sourceFrame: CGRect { background == nil ? selectionRect : CGRect(origin: .zero, size: screenSize) }
  private var pixelRect: CGRect { ScreenshotGeometry.pixels(for: canvasRect, in: sourceFrame, imageSize: imageSize) }
  private var scale: CGFloat { canvasSize.width / pixelRect.width }
  private var compact: Bool { screenSize.width < 650 }
  private var toolbarWidth: CGFloat { min(compact ? 344 : 622, screenSize.width - 24) }
  private var hasStatusMessage: Bool { error != nil || app.storageNotice != nil || saved }
  private var toolbarHeight: CGFloat { (compact ? 86 : 48) + 43 + (hasStatusMessage ? 32 : 0) }
  private var shortcutsEnabled: Bool {
    action == nil && textPoint == nil && !editingText && !showingText && !showingPalette
      && resizeStart == nil && stroke.isEmpty && shape == nil && !ignoringDrag
  }
  private func clampedOrigin(_ point: CGPoint) -> CGPoint {
    CGPoint(x: max(12, min(point.x, screenSize.width - toolbarWidth - 12)),
            y: max(12, min(point.y, screenSize.height - toolbarHeight - 12)))
  }
  private var toolbarOrigin: CGPoint {
    if let toolbarPosition { return clampedOrigin(toolbarPosition) }
    let height = toolbarHeight
    let y: CGFloat
    if canvasRect.maxY + 12 + height <= screenSize.height - 12 { y = canvasRect.maxY + 12 }
    else if canvasRect.minY - 12 - height >= 12 { y = canvasRect.minY - 12 - height }
    else { y = canvasRect.maxY - height - 12 }
    return clampedOrigin(CGPoint(x: canvasRect.midX - toolbarWidth / 2, y: y))
  }

  private typealias Tool = ScreenshotTool
  private typealias Ink = ScreenshotInk
  @State private var action: ScreenshotAction?
  @State private var conversation: ScreenshotConversation?
  @State private var tableImage: CGImage?
  @State private var table: ScreenshotTable?
  @State private var textStudioError: String?
  @State private var feedback: FeedbackSession?
  // Anchor feedback coordinates to the crop as it was when the session began.
  @State private var feedbackBase = ScreenshotHistory()
  @State private var feedbackBasePixels = CGRect.zero
  @State private var appliedFeedbackCrop = CGRect.zero
  @State private var appliedFeedbackCovers: [CGRect] = []
  @State private var panelOpposite = false
  @State private var tool = Tool.rectangle
  @State private var ink = Ink.red
  @State private var original: CGImage?
  @State private var preview: NSImage?
  @State private var history = ScreenshotHistory()
  @State private var toolbarPosition: CGPoint?
  @State private var toolbarDragStart: CGPoint?
  @State private var showingPalette = false
  @State private var lineWidth: CGFloat = 2.5
  @State private var dragImage: CGImage?
  @State private var ignoringDrag = false
  @State private var shape: CGRect?
  @State private var stroke: [CGPoint] = []
  @State private var liveFrame: CGRect?
  @State private var resizeStart: CGRect?
  @State private var textPoint: CGPoint?
  @State private var textSize: CGFloat = 20
  @State private var text = ""
  @State private var needsSave = false
  @State private var error: String?
  @State private var saved = false
  @State private var discarding = false
  @State private var showingText = false
  @State private var recognizedText = ""
  @State private var hasRecognitionResult = false
  @State private var recognitionError: String?
  @State private var isRecognizing = false
  @State private var copiedText = false
  @State private var copyFailed = false
  @State private var recognizedCrop: CGRect?
  @State private var retryAction: Retry = .preview
  private enum Retry { case preview, save, finish, studio }
  @State private var recognitionTask: Task<Void, Never>?
  @FocusState private var editingText: Bool

  private var imageSize: CGSize {
    CGSize(width: original?.width ?? 1, height: original?.height ?? 1)
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      ScreenshotBackdropView(image: background, size: screenSize)
      if action == .feedback, let feedback {
        FeedbackCanvas(session: feedback)
          .frame(width: canvasSize.width, height: canvasSize.height)
          .offset(x: canvasRect.minX, y: canvasRect.minY)
      } else {
        canvas.allowsHitTesting(action == nil).offset(x: canvasRect.minX, y: canvasRect.minY)
      }
      if original != nil && action == nil { resizeControls }
      if action == nil && (resizeStart != nil || tool == .move) {
        Text("\(Int(pixelRect.width)) × \(Int(pixelRect.height)) px")
          .font(.system(size: 11, weight: .medium, design: .monospaced))
          .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 4)
          .background(.black.opacity(0.7), in: Capsule())
          .offset(x: max(8, min(canvasRect.minX + 8, screenSize.width - 155)), y: max(8, canvasRect.minY - 30))
          .allowsHitTesting(false)
      }
      if let action {
        workspacePanel(action)
      } else {
        VStack(spacing: 6) {
          actionBar
          toolbar
          if hasStatusMessage { statusMessage }
        }.frame(width: toolbarWidth).offset(x: toolbarOrigin.x, y: toolbarOrigin.y)
          .opacity(resizeStart == nil ? 1 : 0).allowsHitTesting(resizeStart == nil)
      }
    }.frame(width: screenSize.width, height: screenSize.height)
    .coordinateSpace(name: "screenshotScreen")
    .background(CaptureKeyHandler(handle: editorKeyDown))
    .foregroundStyle(SettingsTheme.foreground)
    .tint(SettingsTheme.accent)
    .onAppear { if original == nil { load() } }
    .onChange(of: imageURL) { _, _ in load() }
    .onChange(of: tool) { _, _ in _ = commitText() }
    .onChange(of: editingText) { _, focused in if !focused { _ = commitText() } }
    .onExitCommand { if action != nil { closeAction() } else { cancel() } }
    .onChange(of: showingText) { _, visible in
      if !visible { recognitionTask?.cancel(); isRecognizing = false }
    }
    .onDisappear { discarding = true; recognitionTask?.cancel(); closeAction(); NSCursor.arrow.set() }
  }

  private var canvas: some View {
    ZStack(alignment: .topLeading) {
        if let preview {
          if let dragImage {
            Image(decorative: dragImage, scale: 1).resizable()
              .frame(width: sourceFrame.width, height: sourceFrame.height)
              .offset(x: sourceFrame.minX - canvasRect.minX, y: sourceFrame.minY - canvasRect.minY)
              .allowsHitTesting(false)
          } else {
            Image(nsImage: preview).resizable().frame(width: canvasSize.width, height: canvasSize.height)
          }
          Color.clear.frame(width: canvasSize.width, height: canvasSize.height)
            .contentShape(Rectangle()).gesture(drawing(scale: scale))
            .onHover { inside in
              guard resizeStart == nil else { return }
              (inside ? (tool == .move ? NSCursor.openHand : .crosshair) : NSCursor.arrow).set()
            }
            .accessibilityElement()
            .accessibilityLabel(app.tr("截图选区", "Screenshot selection"))
            .accessibilityValue("\(Int(pixelRect.width)) × \(Int(pixelRect.height)) px")
          if let shape {
            Path { path in
              let rect = CGRect(origin: .zero, size: CGSize(width: shape.width * scale, height: shape.height * scale))
              if tool == .rectangle { path.addRect(rect) } else { path.addEllipse(in: rect) }
            }.stroke(Color(nsColor: ink.color), lineWidth: lineWidth)
              .frame(width: shape.width * scale, height: shape.height * scale)
              .offset(x: (shape.minX - pixelRect.minX) * scale, y: (shape.minY - pixelRect.minY) * scale)
              .allowsHitTesting(false)
          }
          if !stroke.isEmpty {
            let path = tool == .arrow && stroke.count == 2
              ? ScreenshotRenderer.arrowPath(from: stroke[0], to: stroke[1], width: lineWidth / scale)
              : ScreenshotRenderer.strokePath(stroke)
            Path(path)
              .applying(CGAffineTransform(translationX: -pixelRect.minX, y: -pixelRect.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
              .stroke(Color(nsColor: ink.color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
              .allowsHitTesting(false)
          }
          if let textPoint {
            TextField(app.tr("输入文字，回车完成", "Type text, Return to finish"), text: $text)
              .textFieldStyle(.plain).font(.system(size: textSize * scale, weight: .semibold))
              .foregroundStyle(Color(nsColor: ink.color))
              .background(ink == .white ? Color.black.opacity(0.65) : Color.white.opacity(0.95))
              .frame(width: max(1, (pixelRect.maxX - textPoint.x) * scale), alignment: .leading)
              .offset(x: (textPoint.x - pixelRect.minX) * scale, y: (textPoint.y - pixelRect.minY) * scale)
              .focused($editingText).onSubmit { finish() }
          }
        }
      }.frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading).clipped()
      .overlay(Rectangle().stroke(.white.opacity(0.8), lineWidth: 1).allowsHitTesting(false))
  }

  private var actionBar: some View {
    HStack(spacing: 4) {
      ForEach(ScreenshotAction.allCases, id: \.self) { option in
        Button { openAction(option) } label: {
          Group {
            if compact { Image(systemName: option.symbol).frame(width: 24) }
            else if action != nil { Text(option.title(app)) }
            else { Label(option.title(app), systemImage: option.symbol) }
          }.padding(.horizontal, 7).frame(height: 30)
        }.buttonStyle(CaptureButtonStyle(selected: action == option))
          .disabled(original == nil)
          .keyboardShortcut(option == .table && shortcutsEnabled ? KeyboardShortcut("g", modifiers: [.shift, .command]) : nil)
          .accessibilityLabel(option.title(app))
          .help(actionHelp(option))
      }
      if action == nil {
        Divider().frame(height: 16)
        Button { addImage() } label: {
          Label(app.tr("加入工作台", "Add to Studio"), systemImage: "rectangle.stack.badge.plus")
            .padding(.horizontal, 7).frame(height: 30)
        }.buttonStyle(CaptureButtonStyle())
          .disabled(original == nil || resizeStart != nil || shape != nil || !stroke.isEmpty)
          .keyboardShortcut(shortcutsEnabled ? KeyboardShortcut(.return, modifiers: [.shift, .command]) : nil)
          .help(app.tr("将当前标注图加入工作台 ⇧⌘↩", "Add the annotated crop to Studio ⇧⌘↩"))
      }
    }.font(.system(size: 13, weight: .semibold))
      .padding(3).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
  }

  private func actionHelp(_ option: ScreenshotAction) -> String {
    switch option {
    case .translate:
      let receiver = conversation?.service ?? app.configurations.current
      let destination = receiver?.testStatus == .passed ? receiver?.receiver : nil
      return app.tr("翻译将发送勾选的原文和目标语言", "Translate sends checked passages and the target language")
        + (destination.map { " → " + $0 } ?? "")
    case .ask: return app.tr("根据文字提问，发送图片前先预览", "Ask about text or preview an image request")
    case .feedback: return app.tr("在本机标注位置与说明", "Mark positions and record notes on this Mac")
    case .table: return app.tr("本机提取规则表格 ⇧⌘G", "Read a regular table on device ⇧⌘G")
    }
  }

  private func workspacePanel(_ selected: ScreenshotAction) -> some View {
    let margin: CGFloat = 10
    let readingTable = selected == .table
    let width = min(readingTable ? 896 : 382, screenSize.width - margin * 2)
    let height = min(readingTable ? 720 : 540, screenSize.height - margin * 2)
    let rightSpace = screenSize.width - canvasRect.maxX
    let preferRight = rightSpace >= canvasRect.minX
    let onRight = panelOpposite ? !preferRight : preferRight
    let preferredX = onRight ? canvasRect.maxX + margin : canvasRect.minX - width - margin
    let x = readingTable ? (screenSize.width - width) / 2 : min(max(margin, preferredX), screenSize.width - width - margin)
    // If neither side fits, use room above or below before covering the crop.
    let verticalRoom = max(canvasRect.minY, screenSize.height - canvasRect.maxY)
    let useVertical = !readingTable && !panelOpposite && max(rightSpace, canvasRect.minX) < width && verticalRoom >= 260
    let actualHeight = useVertical ? min(height, verticalRoom - margin * 2) : height
    let preferredY = useVertical
      ? (canvasRect.minY >= screenSize.height - canvasRect.maxY ? canvasRect.minY - actualHeight - margin : canvasRect.maxY + margin)
      : canvasRect.midY - height / 2
    let y = readingTable ? (screenSize.height - height) / 2 : min(max(margin, preferredY), screenSize.height - actualHeight - margin)
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        actionBar
        Spacer(minLength: 0)
        if !readingTable {
          Button { panelOpposite.toggle() } label: { Image(systemName: "arrow.left.arrow.right") }
            .help(app.tr("面板移到另一侧", "Move panel to the other side"))
        }
        Button { closeAction() } label: { Image(systemName: "xmark") }
          .help(app.tr("返回截图 Esc", "Back to capture Esc"))
      }.buttonStyle(.borderless)
      Divider()
      if selected == .feedback, let feedback {
        FeedbackPanel(session: feedback, saveCapture: saveBeforeStudio)
      }
      else if readingTable, let tableImage {
        ScreenshotTablePanel(image: tableImage, grid: $table, tr: app.tr, copy: app.delivery.copyText) { tsv in
          addText(tsv, isTable: true)
        }
      } else if let conversation {
        ScrollView {
          ScreenshotConversationPanel(session: conversation, action: selected, addText: { addText($0) }).id(selected)
        }
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }.padding(12).frame(width: width, height: actualHeight, alignment: .topLeading)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
      .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(SettingsTheme.border))
      .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
      .offset(x: useVertical ? max(margin, min(canvasRect.midX - width / 2, screenSize.width - width - margin)) : x, y: y)
  }

  private func openAction(_ selected: ScreenshotAction) {
    guard selected != action, commitText() else { return }
    closeAction()
    switch selected {
    case .feedback:
      if feedback == nil {
        guard let image = render() else { return }
        feedbackBase = history
        feedbackBasePixels = pixelRect
        appliedFeedbackCrop = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        appliedFeedbackCovers = []
        feedback = FeedbackSession(image: image, app: app, source: .init(imageURL, frame: selection(for: image).frame))
      }
    case .table:
      guard let image = render() else {
        error = app.tr("无法读取选区图，请重试。", "Could not read the crop. Try again.")
        return
      }
      tableImage = image
    case .translate, .ask:
      if conversation == nil {
        guard let image = render() else { return }
        conversation = ScreenshotConversation(image: image, app: app)
      }
      conversation?.open(selected)
    }
    action = selected
  }

  private func closeAction() {
    feedback?.cancelVoice(); conversation?.close(); tableImage = nil
    applyFeedbackEdits()
    action = nil
  }

  private func applyFeedbackEdits() {
    if action == .feedback, let document = feedback?.document,
       document.crop != appliedFeedbackCrop || document.covers != appliedFeedbackCovers {
      // Rebuild from the entry state so undoing or adjusting a cover inside
      // feedback also updates copying, OCR and subsequent conversations.
      var edited = feedbackBase
      let offset = feedbackBasePixels.origin
      if !document.covers.isEmpty {
        edited.add(.privacyCovers(document.covers.map { $0.offsetBy(dx: offset.x, dy: offset.y) }))
      }
      let next = document.crop.offsetBy(dx: offset.x, dy: offset.y)
      if next != feedbackBasePixels {
        edited.setCrop(ScreenshotGeometry.frame(for: next, in: sourceFrame, imageSize: imageSize), original: selectionRect)
      }
      history = edited
      appliedFeedbackCrop = document.crop
      appliedFeedbackCovers = document.covers
      conversation = nil; table = nil; recognizedCrop = nil; recognizedText = ""; hasRecognitionResult = false
      needsSave = true; _ = updatePreview()
    }
  }

  private var toolbar: some View {
    let layout = compact ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
    return layout {
      HStack(spacing: 2) {
        VStack(spacing: 2) {
          ForEach(0..<3, id: \.self) { _ in
            HStack(spacing: 2) { Circle().frame(width: 2.5, height: 2.5); Circle().frame(width: 2.5, height: 2.5) }
          }
        }.foregroundStyle(SettingsTheme.secondary)
          .frame(width: 22, height: 32).contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("screenshotScreen"))
            .onChanged { drag in
              if toolbarDragStart == nil { toolbarDragStart = toolbarOrigin }
              if let start = toolbarDragStart {
                toolbarPosition = clampedOrigin(CGPoint(x: start.x + drag.translation.width, y: start.y + drag.translation.height))
              }
            }.onEnded { _ in toolbarDragStart = nil })
          .onTapGesture(count: 2) { toolbarPosition = nil }
          .help(app.tr("拖动工具栏，双击归位", "Drag toolbar, double-click to reset"))
          .accessibilityLabel(app.tr("工具栏归位", "Reset toolbar position"))
          .accessibilityAction { toolbarPosition = nil }
        ForEach(Tool.allCases, id: \.self) { option in
          let item = option.label
          let name = app.tr(item.zh, item.en)
          Button { tool = option } label: {
            Group {
              if option == .text { Text(verbatim: "T").font(.system(size: 18, weight: .semibold, design: .serif)) }
              else { Image(systemName: item.symbol) }
            }.frame(width: 32, height: 32)
          }.buttonStyle(CaptureButtonStyle(selected: tool == option))
            .keyboardShortcut(shortcutsEnabled ? KeyboardShortcut(KeyEquivalent(item.key), modifiers: []) : nil)
            .accessibilityLabel(name)
            .accessibilityAddTraits(tool == option ? .isSelected : [])
            .help(name + "  " + String(item.key).uppercased() + toolHint(option))
        }
        Divider().frame(height: 20).padding(.horizontal, 4)
        Button { showingPalette.toggle() } label: {
          HStack(spacing: 4) {
            Circle().fill(Color(nsColor: ink.color)).frame(width: 17, height: 17)
              .overlay(Circle().stroke(.black.opacity(0.18), lineWidth: 0.75))
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
          }.frame(width: 40, height: 32)
        }.popover(isPresented: $showingPalette) { palette }
          .help(app.tr("颜色和粗细", "Color and weight"))
          .accessibilityLabel(app.tr("颜色和粗细", "Color and weight"))
          .accessibilityValue(app.tr(ink.name.0, ink.name.1))
      }
      if !compact { Divider().frame(height: 20) }
      HStack(spacing: 2) {
        Button { undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 32, height: 32) }
          .disabled(!history.canUndo && textPoint == nil)
          .keyboardShortcut(shortcutsEnabled ? KeyboardShortcut("z", modifiers: .command) : nil)
          .help(app.tr("撤销 ⌘Z", "Undo ⌘Z")).accessibilityLabel(app.tr("撤销", "Undo"))
        Button { redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 32, height: 32) }
          .disabled(!history.canRedo || textPoint != nil)
          .keyboardShortcut(shortcutsEnabled ? KeyboardShortcut("z", modifiers: [.shift, .command]) : nil)
          .help(app.tr("重做 ⇧⌘Z", "Redo ⇧⌘Z")).accessibilityLabel(app.tr("重做", "Redo"))
        Divider().frame(height: 20).padding(.horizontal, 4)
        Button { showingText = true; extractText() } label: {
          Image(systemName: "text.viewfinder").frame(width: 32, height: 32)
        }.disabled(original == nil)
          .keyboardShortcut(shortcutsEnabled ? KeyboardShortcut("t", modifiers: [.shift, .command]) : nil)
          .help(app.tr("本机提取选区文字 ⇧⌘T", "Extract text on device ⇧⌘T"))
          .accessibilityLabel(app.tr("提取文字", "Extract text"))
          .popover(isPresented: $showingText) { textExtraction }
        Button { save() } label: { Image(systemName: "square.and.arrow.down").frame(width: 32, height: 32) }
          .disabled(original == nil)
          .keyboardShortcut(showingText || showingPalette ? nil : KeyboardShortcut("s", modifiers: .command))
          .help(app.tr("另存 PNG ⌘S", "Save PNG as… ⌘S")).accessibilityLabel(app.tr("另存 PNG", "Save PNG as…"))
        Button { cancel() } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
          .help(app.tr("取消 Esc", "Cancel Esc")).accessibilityLabel(app.tr("取消", "Cancel"))
        Button { finish() } label: {
          Label(app.tr("复制", "Copy"), systemImage: "doc.on.doc")
            .font(.system(size: 13, weight: .semibold)).frame(width: 80, height: 32)
        }.buttonStyle(CaptureButtonStyle(primary: true))
          .keyboardShortcut(shortcutsEnabled ? .defaultAction : nil)
          .disabled(original == nil)
          .help(app.tr("完成并复制 ↵", "Finish and copy ↵"))
      }
    }.buttonStyle(CaptureButtonStyle())
      .font(.system(size: 15, weight: .medium))
      .frame(width: toolbarWidth, height: compact ? 86 : 48)
      .background(SettingsTheme.card.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SettingsTheme.border, lineWidth: 0.75))
      .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
  }

  private func toolHint(_ option: Tool) -> String {
    switch option {
    case .move: app.tr(" · 方向键微调，⇧ 加速", " · Arrow keys to nudge, ⇧ for larger steps")
    case .rectangle, .ellipse: app.tr(" · 按住 ⇧ 等比绘制", " · Hold ⇧ for equal sides")
    case .line, .arrow: app.tr(" · 按住 ⇧ 对齐 45°", " · Hold ⇧ to snap to 45°")
    default: ""
    }
  }

  private var palette: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(app.tr("标注颜色", "Color")).font(.headline)
      HStack(spacing: 4) {
        ForEach(Ink.allCases, id: \.self) { color in
          Button { ink = color } label: {
            Circle().fill(Color(nsColor: color.color))
              .overlay(Circle().stroke(.black.opacity(0.18), lineWidth: 0.75))
              .frame(width: 22, height: 22)
              .overlay {
                if ink == color {
                  Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(color == .yellow || color == .white ? Color.black : .white)
                }
              }.frame(width: 32, height: 32).contentShape(Rectangle())
          }.buttonStyle(.plain).help(app.tr(color.name.0, color.name.1))
            .accessibilityLabel(app.tr(color.name.0, color.name.1))
            .accessibilityAddTraits(ink == color ? .isSelected : [])
        }
      }
      Text(app.tr("线条粗细", "Stroke weight")).font(.headline)
      HStack(spacing: 6) {
        ForEach([CGFloat(1.5), 2.5, 5], id: \.self) { width in
          Button { lineWidth = width } label: {
            Capsule().frame(width: 32, height: width).frame(width: 64, height: 30)
          }.buttonStyle(CaptureButtonStyle(selected: width == lineWidth))
            .accessibilityLabel("\(width.formatted()) pt")
            .accessibilityAddTraits(width == lineWidth ? .isSelected : [])
        }
      }
    }.padding(14).foregroundStyle(SettingsTheme.foreground)
  }

  private var statusMessage: some View {
    HStack(spacing: 8) {
        if let message = error ?? app.storageNotice {
          Text(message).lineLimit(1)
          Button(app.tr("重试", "Retry")) {
            if original == nil { load() }
            else if error != nil {
              switch retryAction {
              case .save: save()
              case .finish: finish()
              case .studio: addImage()
              case .preview: _ = updatePreview()
              }
            }
            else { app.retryLocalSave() }
          }
        } else if saved {
          Text(app.tr("已保存图片", "Image saved"))
        }
      }.font(.caption).padding(.horizontal, 10).padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule()).frame(height: 26)
  }

  private var resizeControls: some View {
    ForEach(ScreenshotHandle.allCases, id: \.self) { handle in
      let anchor = handle.anchor
      let width: CGFloat = anchor.x == 0.5 ? max(1, canvasSize.width - 20) : min(18, canvasSize.width)
      let height: CGFloat = anchor.y == 0.5 ? max(1, canvasSize.height - 20) : min(18, canvasSize.height)
      // Keep the inner edge available for drawing. On a screen boundary the entire hit area stays inside.
      let centerX = canvasRect.minX + canvasSize.width * anchor.x
      let centerY = canvasRect.minY + canvasSize.height * anchor.y
      let x = min(max(0, centerX - width / 2 + (anchor.x - 0.5) * 8), screenSize.width - width)
      let y = min(max(0, centerY - height / 2 + (anchor.y - 0.5) * 8), screenSize.height - height)
      Color.clear.frame(width: width, height: height).contentShape(Rectangle())
        .overlay {
          RoundedRectangle(cornerRadius: 3).fill(.white)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(SettingsTheme.accent, lineWidth: 1.25))
            .frame(width: anchor.x == 0.5 ? 18 : 8, height: anchor.y == 0.5 ? 18 : 8)
            .offset(x: centerX - x - width / 2, y: centerY - y - height / 2)
            .allowsHitTesting(false)
        }
        .offset(x: x, y: y)
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("screenshotScreen"))
          .onChanged { value in adjustCrop(value.translation, handle: handle) }
          .onEnded { _ in endCrop() })
        .onHover { inside in (inside ? handle.cursor : NSCursor.arrow).set() }
        .help(app.tr("拖动边缘或角点调整截图范围", "Drag edges or corners to resize the selection"))
    }
  }

  private var textExtraction: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label(app.tr("提取文字", "Extract text"), systemImage: "text.viewfinder").font(.headline)
        Spacer()
        Text(app.tr("本机识别", "On-device")).font(.caption).foregroundStyle(.secondary)
      }
      if isRecognizing {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text(app.tr("正在识别选区文字…", "Recognizing text in the selection…"))
        }.frame(maxWidth: .infinity, minHeight: 180)
      } else if let recognitionError {
        Text(recognitionError).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 180)
      } else if !hasRecognitionResult {
        Text(app.tr("选区里没有识别到文字。试试调整范围，让文字更清晰完整。",
                    "No text found. Adjust the selection to include clear, complete text."))
          .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 180)
      } else {
        TextEditor(text: $recognizedText).font(.system(size: 14))
          .scrollContentBackground(.hidden).padding(8).frame(height: 180)
          .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
          .accessibilityLabel(app.tr("识别结果，可编辑", "Recognized text, editable"))
          .onChange(of: recognizedText) { _, _ in copiedText = false; copyFailed = false; textStudioError = nil }
        if let textStudioError { Text(textStudioError).font(.caption).foregroundStyle(SettingsTheme.warning) }
        if copyFailed {
          Text(app.tr("复制失败，文字已保留，请重试。", "Copy failed. Your edits are intact. Try again."))
            .font(.caption).foregroundStyle(SettingsTheme.warning)
        }
      }
      if !isRecognizing && hasRecognitionResult {
        Button {
          textStudioError = addText(recognizedText)
          if textStudioError == nil { showingText = false }
        } label: {
          Label(app.tr("文字加入工作台", "Add text to Studio"), systemImage: "rectangle.stack.badge.plus")
        }.disabled(recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      HStack {
        Button(app.tr("返回截图", "Back")) { showingText = false }
        Spacer()
        if !isRecognizing { Button(app.tr("重新识别", "Try again")) { extractText(force: true) } }
        Button {
          copiedText = app.delivery.copyText(recognizedText)
          copyFailed = !copiedText
        } label: {
          Label(copiedText ? app.tr("已复制", "Copied") : app.tr("复制文字", "Copy text"),
                systemImage: copiedText ? "checkmark" : "doc.on.doc")
        }.buttonStyle(.borderedProminent)
          .disabled(isRecognizing || recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }.controlSize(.regular)
    }.padding(18).frame(width: min(400, screenSize.width - 48)).buttonStyle(.automatic)
      .foregroundStyle(SettingsTheme.foreground).tint(SettingsTheme.accent)
  }

  private func extractText(force: Bool = false) {
    textStudioError = nil
    if !force, recognizedCrop == pixelRect, hasRecognitionResult {
      _ = commitText(); copiedText = false; copyFailed = false
      return
    }
    copyFailed = false; recognizedCrop = nil
    recognitionTask?.cancel()
    recognizedText = ""; hasRecognitionResult = false; recognitionError = nil; copiedText = false; isRecognizing = false
    // Read the untouched crop so annotation strokes do not become OCR input.
    guard commitText(), let image = render(includeMarks: false) else {
      recognitionError = app.tr("无法读取截图，请返回后重试。", "Could not read the screenshot. Go back and retry.")
      return
    }
    let crop = pixelRect
    isRecognizing = true
    recognitionTask = Task {
      do {
        let result = try await ScreenshotTextRecognizer.recognize(image)
        guard !Task.isCancelled, !discarding, crop == pixelRect else { return }
        recognizedCrop = crop
        recognizedText = result; hasRecognitionResult = !result.isEmpty; isRecognizing = false
      } catch {
        guard !Task.isCancelled, !discarding else { return }
        recognitionError = app.tr("文字识别未完成，请重试。", "Text recognition failed. Try again.")
        isRecognizing = false
      }
    }
  }

  private func cancel() {
    discarding = true
    recognitionTask?.cancel()
    cancelText()
    onCancel()
  }

  private func load() {
    closeAction(); conversation = nil; feedback = nil; table = nil; panelOpposite = false
    recognitionTask?.cancel(); showingText = false
    original = nil; preview = nil; history = ScreenshotHistory(); shape = nil; stroke = []; liveFrame = nil
    resizeStart = nil; dragImage = nil; toolbarPosition = nil; recognizedCrop = nil; ignoringDrag = false
    cancelText(); needsSave = false; saved = false; discarding = false
    guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      error = app.tr("无法打开截图，请重试。", "Could not open the screenshot. Try again.")
      return
    }
    original = background ?? image
    retryAction = .preview
    _ = updatePreview()
  }

  private func point(_ point: CGPoint, scale: CGFloat) -> CGPoint {
    CGPoint(x: min(max(pixelRect.minX, pixelRect.minX + (point.x - canvasRect.minX) / scale), pixelRect.maxX),
            y: min(max(pixelRect.minY, pixelRect.minY + (point.y - canvasRect.minY) / scale), pixelRect.maxY))
  }

  private func adjustCrop(_ translation: CGSize, handle: ScreenshotHandle? = nil) {
    guard !ignoringDrag, let original else { return }
    if resizeStart == nil {
      guard commitText() else { return }
      recognitionTask?.cancel()
      resizeStart = canvasRect
      // Clip one composite throughout the drag instead of redrawing all marks for every event.
      if history.marks.isEmpty { dragImage = original }
      else {
        dragImage = ScreenshotRenderer.render(source: original, pixels: CGRect(origin: .zero, size: imageSize), marks: history.marks)
      }
    }
    guard let resizeStart else { return }
    if let handle {
      liveFrame = ScreenshotGeometry.resized(resizeStart, handle: handle, translation: translation, within: sourceFrame)
      handle.cursor.set()
    } else {
      let delta = CGSize(width: (translation.width * imageSize.width / sourceFrame.width).rounded(),
                         height: (translation.height * imageSize.height / sourceFrame.height).rounded())
      let pixels = ScreenshotGeometry.pixels(for: resizeStart, in: sourceFrame, imageSize: imageSize)
      let moved = ScreenshotGeometry.moved(pixels, by: delta, within: CGRect(origin: .zero, size: imageSize))
      liveFrame = ScreenshotGeometry.frame(for: moved, in: sourceFrame, imageSize: imageSize)
      NSCursor.closedHand.set()
    }
  }

  private func endCrop() {
    defer { ignoringDrag = false; NSCursor.arrow.set() }
    guard let resizeStart else { return }
    let snapped = ScreenshotGeometry.frame(for: pixelRect, in: sourceFrame, imageSize: imageSize)
    liveFrame = nil; self.resizeStart = nil; dragImage = nil
    guard snapped != resizeStart else { return }
    history.setCrop(snapped, original: selectionRect)
    didEdit()
  }

  private func editorKeyDown(_ event: NSEvent) -> Bool {
    if event.keyCode == 53 {
      if action != nil { closeAction(); return true }
      if showingText { showingText = false; return true }
      if showingPalette { showingPalette = false; return true }
      if resizeStart != nil || shape != nil || !stroke.isEmpty {
        ignoringDrag = true; liveFrame = nil; resizeStart = nil; dragImage = nil; shape = nil; stroke = []
        NSCursor.arrow.set()
        return true
      }
      if textPoint != nil { cancelText(); return true }
      return false
    }
    guard shortcutsEnabled, original != nil, !ignoringDrag,
          event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
    let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
    let delta: CGSize
    switch event.keyCode {
    case 123: delta = CGSize(width: -step, height: 0)
    case 124: delta = CGSize(width: step, height: 0)
    case 125: delta = CGSize(width: 0, height: step)
    case 126: delta = CGSize(width: 0, height: -step)
    default: return false
    }
    let moved = ScreenshotGeometry.moved(pixelRect, by: delta, within: CGRect(origin: .zero, size: imageSize))
    if moved != pixelRect {
      history.setCrop(ScreenshotGeometry.frame(for: moved, in: sourceFrame, imageSize: imageSize), original: selectionRect)
      didEdit()
    }
    return true
  }

  private func drawing(scale: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: tool == .text || tool == .pen ? 0 : 2, coordinateSpace: .named("screenshotScreen"))
      .onChanged { value in
        guard !ignoringDrag, tool != .text else { return }
        if tool == .move { adjustCrop(value.translation); return }
        let start = point(value.startLocation, scale: scale)
        var end = point(value.location, scale: scale)
        if tool == .pen {
          if stroke.isEmpty { stroke = [start] }
          if let last = stroke.last, hypot(end.x - last.x, end.y - last.y) * scale >= 0.5 { stroke.append(end) }
          return
        }
        if NSEvent.modifierFlags.contains(.shift) {
          end = ScreenshotGeometry.constrained(from: start, to: end, tool: tool, within: pixelRect)
        }
        if tool == .line || tool == .arrow { stroke = [start, end]; return }
        shape = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                         width: abs(end.x - start.x), height: abs(end.y - start.y))
      }
      .onEnded { value in
        defer { ignoringDrag = false; shape = nil; stroke = [] }
        guard !ignoringDrag else { return }
        let width = lineWidth / scale
        switch tool {
        case .move: endCrop()
        case .pen:
          guard !stroke.isEmpty else { return }
          let end = point(value.location, scale: scale)
          if stroke.last != end { stroke.append(end) }
          history.add(.stroke(stroke, width, ink)); didEdit()
        case .arrow, .line:
          guard let start = stroke.first, let end = stroke.last, hypot(end.x - start.x, end.y - start.y) * scale >= 2 else { return }
          history.add(tool == .arrow ? .arrow(start, end, width, ink) : .stroke(stroke, width, ink))
          didEdit()
        case .rectangle, .ellipse:
          guard let shape, shape.width * scale >= 2, shape.height * scale >= 2 else { return }
          history.add(.shape(tool, shape, width, ink)); didEdit()
        case .text:
          guard canvasRect.contains(value.location), commitText() else { return }
          textSize = 20 / scale
          var location = point(value.location, scale: scale)
          location.x = min(location.x, max(pixelRect.minX, pixelRect.maxX - textSize * 3))
          location.y = min(location.y, max(pixelRect.minY, pixelRect.maxY - textSize * 1.5))
          textPoint = location
          editingText = true
        }
      }
  }

  private func cancelText() {
    textPoint = nil; text = ""; editingText = false
  }

  @discardableResult private func commitText() -> Bool {
    guard !discarding, original != nil else { return false }
    guard let textPoint else { return true }
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    cancelText()
    guard !value.isEmpty else { return true }
    history.add(.text(value, textPoint, textSize, ink))
    didEdit()
    return true
  }

  private func didEdit() {
    recognizedCrop = nil; recognizedText = ""; hasRecognitionResult = false
    conversation?.close(); conversation = nil; feedback?.cancelVoice(); feedback = nil; table = nil
    needsSave = true; error = nil; saved = false; retryAction = .preview
    _ = updatePreview()
  }

  private func undo() {
    if textPoint != nil { cancelText(); return }
    guard history.canUndo else { return }
    history.undo(); didEdit()
  }

  private func redo() {
    guard history.canRedo, textPoint == nil else { return }
    history.redo(); didEdit()
  }

  private func render(includeMarks: Bool = true) -> CGImage? {
    guard let original else { return nil }
    return ScreenshotRenderer.render(source: original, pixels: pixelRect, marks: includeMarks ? history.marks : history.marks.filter(\.protectsContent))
  }

  private func updatePreview() -> Bool {
    guard let image = render() else {
      error = app.tr("无法生成标注图片，请重试。", "Could not render annotations. Try again.")
      return false
    }
    preview = NSImage(cgImage: image, size: canvasSize)
    saved = false; error = nil
    return true
  }

  private func selection(for image: CGImage) -> ScreenshotSelection {
    let screen = app.capture.placement?.screenFrame ?? CGRect(origin: .zero, size: screenSize)
    let frame = CGRect(x: screen.minX + canvasRect.minX, y: screen.maxY - canvasRect.maxY,
                       width: canvasRect.width, height: canvasRect.height)
    return ScreenshotSelection(image: image, frame: frame, screenFrame: screen)
  }

  private func persist(image supplied: CGImage? = nil) -> Bool {
    guard needsSave else { return original != nil }
    guard let image = supplied ?? render() else {
      error = app.tr("无法生成标注图片，请重试。", "Could not render annotations. Try again.")
      return false
    }
    let bitmap = NSBitmapImageRep(cgImage: image)
    bitmap.size = canvasSize
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      error = app.tr("无法生成标注图片，请重试。", "Could not create the annotated image. Try again.")
      return false
    }
    preview = NSImage(cgImage: image, size: canvasSize)
    guard app.capture.replaceImage(at: imageURL, pngData: data, selection: selection(for: image)) else {
      error = app.capture.lastError ?? app.tr("保存标注失败，请重试。", "Could not save annotations. Try again.")
      return false
    }
    feedback?.captureSaved(data)
    needsSave = false; error = nil; saved = false
    return true
  }

  // Sending text also closes this window. Commit any edits to Latest Result first.
  private func saveBeforeStudio() -> String? {
    guard !discarding else { return app.tr("截图已关闭。", "The capture was closed.") }
    applyFeedbackEdits()
    guard persist() else {
      let detail = error ?? app.tr("未能保存最近截图。", "Could not save the latest capture.")
      error = nil
      return detail
    }
    return nil
  }

  private var studioFailure: String {
    app.studio.error ?? app.tr("加入工作台失败，请重试。", "Could not add to Studio. Try again.")
  }

  private func addText(_ text: String, isTable: Bool = false) -> String? {
    guard !discarding, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return app.tr("请先选取文字。", "Select text first.")
    }
    if let problem = saveBeforeStudio() { return problem }
    guard app.addToStudio(kind: isTable ? .table : .text, text: text) else { return studioFailure }
    discarding = true
    return nil
  }

  private func addImage() {
    guard commitText() else { return }
    retryAction = .studio
    guard let image = render() else {
      error = app.tr("无法生成标注图片，请重试。", "Could not render annotations. Try again.")
      return
    }
    guard persist(image: image) else { return }
    guard app.addToStudio(kind: .image, text: "", image: image) else { error = studioFailure; return }
    // The Studio callback closes the editor after a successful save. Do not run the Copy completion path.
    discarding = true
  }

  private func finish() {
    guard commitText() else { return }
    retryAction = .finish
    guard persist() else { return }
    guard app.capture.copyImage(imageURL) else {
      error = app.capture.lastError ?? app.tr("复制失败，请再次点击复制。", "Copy failed. Choose Copy to retry.")
      return
    }
    onComplete()
  }

  private func save() {
    guard commitText() else { return }
    retryAction = .save
    guard persist(), let success = app.capture.saveImage(imageURL) else { return }
    saved = success
    error = success ? nil : app.capture.lastError ?? app.tr("保存失败，请重试。", "Save failed. Try again.")
  }
}

struct ScreenshotBackdropView: View {
  let image: CGImage?
  let size: CGSize

  var body: some View {
    ZStack {
      if let image { Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height) }
      Color.black.opacity(0.48)
    }.frame(width: size.width, height: size.height)
  }
}

private struct CaptureButtonStyle: ButtonStyle {
  var selected = false
  var primary = false
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let active = primary || selected
    configuration.label
      .foregroundStyle(active ? SettingsTheme.onAccent : SettingsTheme.foreground)
      .background {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(active ? SettingsTheme.accent : SettingsTheme.accent.opacity(hovered && enabled ? 0.12 : 0))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black.opacity(configuration.isPressed ? 0.14 : 0)))
      }.contentShape(Rectangle()).opacity(enabled ? 1 : 0.35)
      .onHover { hovered = $0 }
  }
}

// Install only on the editor's own window. No global monitor or system-wide shortcuts.
private struct CaptureKeyHandler: NSViewRepresentable {
  let handle: (NSEvent) -> Bool
  final class KeyView: NSView {
    var handle: ((NSEvent) -> Bool)?
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      (window as? ScreenshotWindow)?.editorKeyDown = nil
      super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      (window as? ScreenshotWindow)?.editorKeyDown = { [weak self] event in self?.handle?(event) ?? false }
    }
  }
  func makeNSView(context: Context) -> KeyView { KeyView() }
  func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
}
