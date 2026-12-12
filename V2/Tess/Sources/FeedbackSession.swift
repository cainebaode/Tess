import AppKit
import Observation

@MainActor @Observable
final class FeedbackSession {
  enum Tool { case point, cover, crop }

  let app: AppModel
  let base: CGImage
  let voice: PanelDictation
  private(set) var document: FeedbackDocument
  private(set) var cropped: CGImage
  var tool: Tool = .point
  var selected: UUID?
  var automaticRecording = true
  private(set) var recordingID: UUID?
  var notice: String?
  var pendingCrop: CGRect?
  var pendingOutput: FeedbackOutput?
  var previewMode: PreviewMode = .copy
  enum PreviewMode { case copy, export, studio }

  private var undoStack: [FeedbackDocument] = []
  private var redoStack: [FeedbackDocument] = []
  private var typingID: UUID?
  private var recordingToken: UUID?
  private var draftStore: FeedbackDraftStore { FeedbackRecovery.store(app) }

  private final class Reference {
    weak var value: FeedbackSession?
    init(_ value: FeedbackSession) { self.value = value }
  }
  private static var openSessions: [UUID: Reference] = [:]
  static func existing(_ id: UUID) -> FeedbackSession? { openSessions[id]?.value }

  init(image: CGImage, app: AppModel, restored: FeedbackDocument? = nil, source: FeedbackDocument.Source? = nil) {
    self.app = app
    base = image
    voice = app.makePanelDictation()
    var initial = restored ?? FeedbackDocument(size: CGSize(width: image.width, height: image.height))
    if restored == nil { initial.source = source }
    document = initial
    cropped = image.cropping(to: initial.crop) ?? image
    selected = document.notes.first?.id
    Self.openSessions = Self.openSessions.filter { $0.value.value != nil }
    Self.openSessions[document.id] = Reference(self)
  }

  /// Closing the capture window can outlive a pending speech callback. Invalidate every live draft before deleting the store.
  static func invalidateAll(for app: AppModel) {
    let live = openSessions.values.compactMap(\.value).filter { $0.app === app }
    for session in live {
      session.cancelVoice()
      session.unusable = true
      session.undoStack = []; session.redoStack = []
      session.pendingOutput = nil; session.pendingCrop = nil; session.selected = nil
      openSessions[session.document.id] = nil
      session.document = FeedbackDocument(size: CGSize(width: session.base.width, height: session.base.height))
    }
  }

  private var unusable = false
  var canUndo: Bool { !undoStack.isEmpty }
  var canRedo: Bool { !redoStack.isEmpty }
  func tr(_ zh: String, _ en: String) -> String { app.tr(zh, en) }

  private func mutate(typing: UUID? = nil, _ edit: (inout FeedbackDocument) -> Void) {
    guard !unusable else { return }
    var changed = document
    edit(&changed)
    guard changed != document else { return }
    if typing == nil || typing != typingID {
      undoStack.append(document)
      if undoStack.count > 60 { undoStack.removeFirst() }
    }
    typingID = typing
    redoStack = []
    apply(changed)
  }

  private func apply(_ next: FeedbackDocument) {
    if next.crop != document.crop { cropped = base.cropping(to: next.crop) ?? base }
    let source = document.source
    document = next
    document.source = source
    if !document.notes.contains(where: { $0.id == selected }) { selected = nil }
    pendingOutput = nil
    notice = nil
    do { try draftStore.save(next, base: base) }
    catch { notice = tr("草稿保存失败，请先导出。", "Draft could not be saved. Export a copy.") }
  }

  func captureSaved(_ png: Data) {
    guard !unusable, document.source != nil else { return }
    document.source?.saved(png)
    guard canUndo || canRedo || !document.notes.isEmpty || !document.covers.isEmpty else { return }
    do { try draftStore.save(document, base: base) }
    catch { notice = tr("未能更新反馈草稿。", "Could not update the feedback draft.") }
  }

  func undo() {
    guard let previous = undoStack.popLast() else { return }
    cancelVoice(); typingID = nil
    redoStack.append(document)
    apply(previous)
  }

  func redo() {
    guard let next = redoStack.popLast() else { return }
    cancelVoice(); typingID = nil
    undoStack.append(document)
    apply(next)
  }

  func clear() {
    do {
      try draftStore.clear(document.id)
      cancelVoice()
      Self.openSessions[document.id] = nil
      let source = document.source
      document = FeedbackDocument(size: CGSize(width: base.width, height: base.height))
      document.source = source
      Self.openSessions[document.id] = Reference(self)
      cropped = base
      selected = nil; undoStack = []; redoStack = []; typingID = nil
      pendingOutput = nil; pendingCrop = nil; tool = .point
      notice = tr("已清除反馈草稿。", "Feedback draft cleared.")
    } catch { notice = tr("清除草稿失败，请重试。", "Could not clear the draft. Try again.") }
  }

  func add(_ area: CGRect, startVoice: Bool) -> UUID {
    let id = UUID()
    mutate { $0.notes.append(FeedbackNote(id: id, area: area, text: "")) }
    selected = id
    if startVoice { record(id) }
    return id
  }

  func move(_ id: UUID, by delta: CGSize) { mutate { $0.move(id, by: delta) } }
  func setArea(_ id: UUID, area: CGRect) {
    mutate { doc in
      if let i = doc.notes.firstIndex(where: { $0.id == id }) { doc.notes[i].area = area }
    }
  }
  func setText(_ text: String, for id: UUID) {
    if recordingID == id { cancelVoice() }
    mutate(typing: id) { doc in
      if let i = doc.notes.firstIndex(where: { $0.id == id }) { doc.notes[i].text = text }
    }
  }
  func remove(_ id: UUID) {
    if recordingID == id { cancelVoice() }
    mutate { $0.notes.removeAll { $0.id == id } }
  }
  func reorder(_ id: UUID, to destination: UUID) {
    mutate { doc in
      guard let from = doc.notes.firstIndex(where: { $0.id == id }),
            let to = doc.notes.firstIndex(where: { $0.id == destination }), from != to else { return }
      let note = doc.notes.remove(at: from)
      doc.notes.insert(note, at: to)
    }
  }
  func cover(_ rect: CGRect) { mutate { $0.covers.append(rect.integral) } }

  func proposeCrop(_ rect: CGRect) {
    let crop = rect.integral.intersection(document.crop)
    guard crop.width >= 2, crop.height >= 2 else { return }
    if document.affected(by: crop).isEmpty { acceptCrop(crop) }
    else { pendingCrop = crop }
  }

  func acceptCrop(_ rect: CGRect) {
    cancelVoice()
    mutate { $0.applyCrop(rect) }
    pendingCrop = nil
    tool = .point
  }

  func record(_ id: UUID) {
    guard !unusable, document.notes.contains(where: { $0.id == id }) else { return }
    guard recordingID == nil || recordingID == id else {
      notice = tr("先结束当前条目录音。", "Finish the current note first.")
      return
    }
    cancelVoice()
    let token = UUID()
    recordingToken = token
    recordingID = id
    selected = id
    voice.start(onText: { [weak self] text in
      guard let self, self.recordingToken == token else { return }
      self.recordingID = nil; self.recordingToken = nil
      self.setText(text, for: id)
    }, onError: { [weak self] error in
      guard let self, self.recordingToken == token else { return }
      self.recordingID = nil; self.recordingToken = nil
      self.notice = error + self.tr("，也可直接键入说明。", ". You can also type the note.")
    })
  }

  func finishVoice() {
    guard recordingID != nil else { return }
    if voice.phase == .preparing {
      cancelVoice()
      notice = tr("麦克风刚才尚未就绪，请重录或键入说明。", "The microphone was still starting. Record again or type the note.")
    } else { voice.stop() }
  }
  func cancelVoice() {
    recordingToken = nil
    recordingID = nil
    voice.cancel()
  }

  func preview(_ mode: PreviewMode) {
    guard recordingID == nil else { return }
    do {
      pendingOutput = try FeedbackOutput.render(base: base, document: document, chinese: app.preferences.language.usesChinese)
      previewMode = mode
      notice = nil
    } catch { notice = tr("无法合成反馈图，请缩小选区或缩短说明后重试。", "Could not render feedback. Try a smaller crop or shorter notes.") }
  }

  func copyOutput() {
    guard let output = pendingOutput else { return }
    do {
      let png = try FeedbackOutput.png(output.complete)
      let item = NSPasteboardItem()
      guard item.setData(png, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
      NSPasteboard.general.clearContents()
      guard NSPasteboard.general.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
      pendingOutput = nil; notice = tr("已复制图文反馈 PNG。", "Copied the complete feedback PNG.")
    } catch { notice = tr("复制失败，请重试。", "Copy failed. Try again.") }
  }

  func exportOutput() {
    guard let output = pendingOutput else { return }
    let panel = NSOpenPanel()
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    panel.canChooseDirectories = true; panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = tr("导出到此处", "Export Here")
    guard panel.runModal() == .OK, let directory = panel.url else { return }
    do {
      let destination = try output.export(to: directory)
      pendingOutput = nil
      notice = tr("已导出至 ", "Exported to ") + destination.path
    } catch { notice = tr("导出失败，请选择可写的文件夹后重试。", "Export failed. Choose a writable folder and try again.") }
  }
}
