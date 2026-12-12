import AppKit
import SwiftUI

@MainActor
struct FeedbackCanvas: View {
  let session: FeedbackSession
  @State private var drag: Drag?
  private struct Drag {
    var start: CGPoint
    var location: CGPoint
    var id: UUID?
    var moving: Bool
    var began = Date.now
  }

  var body: some View {
    GeometryReader { geo in
      let crop = session.document.crop
      let scale = min(geo.size.width / crop.width, geo.size.height / crop.height)
      let size = CGSize(width: crop.width * scale, height: crop.height * scale)
      ZStack(alignment: .topLeading) {
        Image(decorative: session.cropped, scale: 1).resizable()
        ForEach(Array(session.document.covers.enumerated()), id: \.offset) { _, cover in
          box(cover, crop: crop, scale: scale, fill: true)
        }
        ForEach(Array(session.document.notes.enumerated()), id: \.element.id) { index, item in
          let area = displayArea(item)
          if !area.isEmpty { box(area, crop: crop, scale: scale, fill: false) }
          let pin = badgeCenter(area, crop: crop, size: size, scale: scale)
          let excluded = session.pendingCrop.map { session.document.affected(by: $0).contains(index) } ?? false
          Text("\(index + 1)").font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(.white).padding(3).frame(minWidth: 24, minHeight: 24)
            .background(excluded ? Color.red : Color(red: 0.025, green: 0.34, blue: 0.25), in: Capsule())
            .overlay(Capsule().stroke(.white, lineWidth: item.id == session.selected ? 2.5 : 1))
            .position(pin)
        }
        if let drag, !drag.moving, session.tool != .point {
          box(area(drag.start, drag.location), crop: crop, scale: scale, fill: session.tool == .cover)
        }
        if let cropRequest = session.pendingCrop {
          box(cropRequest, crop: crop, scale: scale, fill: false)
        }
      }
      .frame(width: size.width, height: size.height).clipped()
      .contentShape(Rectangle()).gesture(gesture(size: size, scale: scale))
      .accessibilityLabel(session.tr("反馈选区，点击添加位置或拖动编号", "Feedback image. Click to add a point or drag a number."))
      .position(x: geo.size.width / 2, y: geo.size.height / 2)
    }
    .background(Color(white: 0.12))
  }

  private func area(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
  }

  private func box(_ rect: CGRect, crop: CGRect, scale: CGFloat, fill: Bool) -> some View {
    Rectangle().fill(fill ? Color.black : Color.clear)
      .overlay { if !fill { Rectangle().strokeBorder(Color.white, lineWidth: 4); Rectangle().strokeBorder(Color.green, lineWidth: 2) } }
      .frame(width: rect.width * scale, height: rect.height * scale)
      .offset(x: (rect.minX - crop.minX) * scale, y: (rect.minY - crop.minY) * scale)
  }

  private func badgeCenter(_ rect: CGRect, crop: CGRect, size: CGSize, scale: CGFloat) -> CGPoint {
    let inset = min(12, min(size.width, size.height) / 2)
    return CGPoint(x: min(max(inset, (rect.minX - crop.minX) * scale), size.width - inset),
                   y: min(max(inset, (rect.minY - crop.minY) * scale), size.height - inset))
  }

  private func displayArea(_ item: FeedbackNote) -> CGRect {
    guard let drag, drag.id == item.id else { return item.area }
    if drag.moving {
      let crop = session.document.crop
      let x = min(max(item.area.minX + drag.location.x - drag.start.x, crop.minX), crop.maxX - item.area.width)
      let y = min(max(item.area.minY + drag.location.y - drag.start.y, crop.minY), crop.maxY - item.area.height)
      return CGRect(origin: CGPoint(x: x, y: y), size: item.area.size)
    }
    return area(drag.start, drag.location)
  }

  private func gesture(size: CGSize, scale: CGFloat) -> some Gesture {
    let crop = session.document.crop
    func pixel(_ point: CGPoint) -> CGPoint {
      CGPoint(x: min(crop.maxX, max(crop.minX, crop.minX + point.x / scale)),
              y: min(crop.maxY, max(crop.minY, crop.minY + point.y / scale)))
    }
    return DragGesture(minimumDistance: 0, coordinateSpace: .local)
      .onChanged { value in
        guard session.pendingCrop == nil, session.pendingOutput == nil else { return }
        if drag == nil {
          let point = pixel(value.startLocation)
          var interaction = Drag(start: point, location: point, moving: false)
          if session.tool == .point {
            if let note = session.document.notes.reversed().first(where: { item in
              let center = badgeCenter(item.area, crop: crop, size: size, scale: scale)
              return hypot(center.x - value.startLocation.x, center.y - value.startLocation.y) <= 15
            }) {
              interaction.id = note.id; interaction.moving = true
              session.selected = note.id
            } else {
              guard session.recordingID == nil else {
                session.notice = session.tr("先结束当前条目录音，再添加下一处。", "Finish the current recording before adding another point.")
                return
              }
              interaction.id = session.add(CGRect(origin: point, size: .zero), startVoice: session.automaticRecording)
            }
          }
          drag = interaction
        }
        drag?.location = pixel(value.location)
      }.onEnded { value in
        defer { drag = nil }
        guard let drag else { return }
        let end = pixel(value.location)
        let rect = area(drag.start, end)
        let distance = hypot(end.x - drag.start.x, end.y - drag.start.y) * scale
        switch session.tool {
        case .point:
          guard let id = drag.id else { return }
          if drag.moving {
            session.move(id, by: CGSize(width: end.x - drag.start.x, height: end.y - drag.start.y))
          } else {
            if distance > 4 && min(rect.width, rect.height) >= 1 { session.setArea(id, area: rect) }
            if Date.now.timeIntervalSince(drag.began) >= 0.4, session.recordingID == id { session.finishVoice() }
          }
        case .cover:
          if distance > 3, !rect.isEmpty { session.cover(rect) }
        case .crop:
          if distance > 3 { session.proposeCrop(rect) }
        }
      }
  }
}

@MainActor
struct FeedbackPanel: View {
  @Bindable var session: FeedbackSession
  let saveCapture: () -> String?
  @State private var confirmingClear = false
  @State private var previewTab = 0
  @State private var enlarged = false
  @FocusState private var focused: UUID?

  private func t(_ zh: String, _ en: String) -> String { session.tr(zh, en) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        if let output = session.pendingOutput { preview(output) }
        else {
          HStack {
            Text(t("逐点反馈", "Point feedback")).font(.headline)
            Spacer()
            Button { session.undo() } label: { Image(systemName: "arrow.uturn.backward") }
              .disabled(!session.canUndo).help(t("撤销", "Undo"))
            Button { session.redo() } label: { Image(systemName: "arrow.uturn.forward") }
              .disabled(!session.canRedo).help(t("恢复", "Redo"))
          }
          Picker(t("标注工具", "Tool"), selection: $session.tool) {
            Text(t("标位置", "Point")).tag(FeedbackSession.Tool.point)
            Text(t("遮盖", "Redact")).tag(FeedbackSession.Tool.cover)
            Text(t("裁剪", "Crop")).tag(FeedbackSession.Tool.crop)
          }.pickerStyle(.segmented).labelsHidden()
          if let crop = session.pendingCrop {
            let affected = session.document.affected(by: crop).map { String($0 + 1) }.joined(separator: "、")
            Text(t("裁剪将移除编号 ", "This crop excludes ") + affected).font(.callout.bold())
            HStack {
              Button(t("调整范围", "Adjust crop")) { session.pendingCrop = nil }
              Button(t("排除并裁剪", "Exclude and crop")) { session.acceptCrop(crop) }
            }
          } else if session.tool == .point {
            Toggle(t("添加位置时录音", "Record when adding a point"), isOn: $session.automaticRecording)
              .toggleStyle(.checkbox)
            Text(session.automaticRecording
                 ? t("点按开始，按「结束录音」完成。也可按住位置说话，松开结束。", "Click to record, then choose Finish. Or hold a point while speaking and release to finish.")
                 : t("点击定位，拖框选择区域。拖动编号可移动位置。", "Click a point or drag a region. Drag a number to move it."))
              .font(.caption).foregroundStyle(.secondary)
          } else {
            Text(session.tool == .cover ? t("拖框遮盖，导出的像素将填为黑色。", "Drag over private details to redact the exported pixels.")
                 : t("在图中拖出要保留的范围。", "Drag a rectangle around the area to keep."))
              .font(.caption).foregroundStyle(.secondary)
          }
          ForEach(Array(session.document.notes.enumerated()), id: \.element.id) { index, note in row(index, note) }
          HStack {
            Button(t("复制反馈图", "Copy feedback PNG")) { session.preview(.copy) }
            Button(t("导出给 Codex", "Export for Codex")) { previewTab = 0; session.preview(.export) }
          }.disabled(!session.document.readyToExport || session.recordingID != nil)
          Button {
            previewTab = 0
            session.preview(.studio)
          } label: {
            Label(t("图文加入工作台", "Add feedback to Studio"), systemImage: "rectangle.stack.badge.plus")
          }.disabled(!session.document.readyToExport || session.recordingID != nil || session.pendingCrop != nil)
          HStack {
            Button(t("复制清单", "Copy list")) {
              session.notice = session.app.delivery.copyText(session.document.markdown(chinese: session.app.preferences.language.usesChinese))
                ? t("已复制编号清单。", "Numbered list copied.") : t("复制失败，请重试。", "Copy failed. Try again.")
            }.disabled(!session.document.readyToExport)
            Spacer()
            Button(t("清除草稿", "Clear draft")) { confirmingClear = true }
              .disabled(!session.canUndo && !session.canRedo && session.document.notes.isEmpty && session.document.covers.isEmpty)
          }
          if !session.document.notes.isEmpty {
            Text(t("草稿保留 24 小时，可从 Tess 菜单恢复。", "Drafts stay for 24 hours. Reopen from the Tess menu."))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        if let notice = session.notice { Text(notice).font(.caption).textSelection(.enabled) }
      }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(.bordered).controlSize(.small)
    .alert(t("清除这份反馈草稿？", "Clear this feedback draft?"), isPresented: $confirmingClear) {
      Button(t("清除", "Clear"), role: .destructive) { session.clear() }
      Button(t("取消", "Cancel"), role: .cancel) {}
    }
    .onDisappear { session.cancelVoice() }
    .onChange(of: session.tool) { _, _ in session.pendingCrop = nil }
  }

  private func row(_ index: Int, _ item: FeedbackNote) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 5) {
        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
          .draggable(item.id.uuidString)
          .help(t("拖动调整顺序", "Drag to reorder"))
        Text("#\(index + 1)").font(.caption.bold())
        Spacer()
        if session.recordingID == item.id {
          PanelDictation.Spirit(dictation: session.voice)
          if session.voice.phase == .transcribing { Text(t("正在识别", "Transcribing")).font(.caption) }
          else { Button(t("结束录音", "Finish")) { session.finishVoice() } }
          Button(t("取消", "Cancel")) { session.cancelVoice() }
        } else {
          Button { session.record(item.id) } label: {
            Image(systemName: "mic")
          }.help(t("重录这条说明", "Record this note again"))
          Menu {
            if index > 0 {
              Button(t("上移", "Move up")) { session.reorder(item.id, to: session.document.notes[index - 1].id) }
            }
            if index + 1 < session.document.notes.count {
              Button(t("下移", "Move down")) { session.reorder(item.id, to: session.document.notes[index + 1].id) }
            }
            Button(t("删除", "Delete"), role: .destructive) { session.remove(item.id) }
          } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
        }
      }
      TextField(t("键入说明", "Type a note"), text: Binding(get: {
        session.document.notes.first { $0.id == item.id }?.text ?? ""
      }, set: { session.setText($0, for: item.id) }), axis: .vertical)
      .lineLimit(1...8).textFieldStyle(.roundedBorder).focused($focused, equals: item.id)
      .onChange(of: focused) { _, id in if id == item.id { session.selected = id } }
    }
    .padding(7).background(session.selected == item.id ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.07),
                           in: RoundedRectangle(cornerRadius: 7))
    .dropDestination(for: String.self) { values, _ in
      guard let value = values.first, let id = UUID(uuidString: value), id != item.id,
            session.document.notes.contains(where: { $0.id == id }) else { return false }
      session.reorder(id, to: item.id)
      return true
    }
  }

  private func preview(_ output: FeedbackOutput) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if session.previewMode == .studio {
        Text(t("加入工作台的图文", "Feedback for Studio")).font(.headline)
      } else {
        Text(session.previewMode == .copy ? t("反馈图预览", "Feedback PNG preview") : t("导出预览", "Export preview")).font(.headline)
      }
      if session.previewMode == .export {
        Picker(t("导出文件", "Export files"), selection: $previewTab) {
          Text("feedback.png").tag(0); Text("feedback.md").tag(1)
        }.pickerStyle(.segmented).labelsHidden()
      }
      if previewTab == 0 || session.previewMode != .export {
        let image = session.previewMode == .copy ? output.complete : output.annotated
        Image(decorative: image, scale: 1).resizable().scaledToFit()
        Button(t("放大查看", "Inspect at full size")) { enlarged = true }
          .popover(isPresented: $enlarged) {
            ScrollView([.horizontal, .vertical]) {
              Image(decorative: image, scale: 1)
            }.frame(width: 560, height: 390)
          }
      } else {
        Text(output.markdown).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
      }
      let notes = session.document.notes.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
      if session.previewMode == .studio {
        Text(verbatim: notes).textSelection(.enabled)
      }
      HStack {
        Button(t("返回编辑", "Back")) { session.pendingOutput = nil }
        if session.previewMode == .studio {
          Button(t("加入工作台", "Add to Studio")) {
            guard session.pendingOutput != nil else { return }
            if let problem = saveCapture() { session.notice = problem; return }
            if session.app.addToStudio(kind: .feedback, text: notes, image: output.annotated) {
              session.pendingOutput = nil
              session.notice = t("已加入工作台。", "Added to Studio.")
            } else {
              session.notice = session.app.studio.error ?? t("加入工作台失败，请重试。", "Could not add to Studio. Try again.")
            }
          }.buttonStyle(.borderedProminent)
        } else {
          Button(session.previewMode == .copy ? t("复制 PNG", "Copy PNG") : t("选择文件夹…", "Choose folder…")) {
            if session.previewMode == .copy { session.copyOutput() } else { session.exportOutput() }
          }.buttonStyle(.borderedProminent)
        }
      }
    }
  }
}
