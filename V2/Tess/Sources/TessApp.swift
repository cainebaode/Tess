import AppKit
import SwiftUI

@main
enum TessApplication {
  @MainActor static func main() {
    let app = NSApplication.shared
    let delegate = TessAppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
    withExtendedLifetime(delegate) {}
  }
}

@MainActor final class TessAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var model: AppModel!
  private var statusItem: NSStatusItem!
  private var menuBarIcon: TessMenuBarIconHost?
  private var rewriteWindow: SelectionRewriteWindow?
  private var resultWindow: NSWindow?
  private var screenshotWindow: ScreenshotWindow?
  private var screenshotDimmingWindows: [NSWindow] = []
  private var choosingScreenshotFile = false
  private var restoreScreenshotAfterFilePanel = false
  private var studioWindow: NSWindow?
  #if TESS_INTERNAL_CHECKS
  private var hudPreviewWindow: NSWindow?
  #endif
  private var returnToStudio = false
  private var hud: HUDWindowController?

  func applicationDidFinishLaunching(_ notification: Notification) {
    TessBrand.registerFonts()
    #if TESS_INTERNAL_CHECKS
    if CommandLine.arguments.contains("--smoke-test") {
      guard let directory = ProcessInfo.processInfo.environment["TESS_DATA_DIRECTORY"],
            directory.hasPrefix("/"),
            URL(fileURLWithPath: directory).standardizedFileURL != FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tess").standardizedFileURL else {
        print("Smoke checks require an explicit isolated TESS_DATA_DIRECTORY.")
        exit(2)
      }
    }
    if CommandLine.arguments.contains("--asr-benchmark") {
      Task { exit(await ASRBenchmark.runFromEnvironment()) }
      return
    }
    if CommandLine.arguments.contains("--hud-preview") {
      hudPreviewWindow = window(title: "Tess · 隔离原生动效预览", size: NSSize(width: 700, height: 720))
      let view = NSHostingView(rootView: HUDPreviewCard(autoplay: ProcessInfo.processInfo.environment["TESS_PREVIEW_AUTOPLAY"] == "1"))
      view.sizingOptions = []
      hudPreviewWindow?.contentView = view
      hudPreviewWindow?.makeKeyAndOrderFront(nil)
      NSApplication.shared.activate(ignoringOtherApps: true)
      return
    }
    #endif
    if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "life.baode.tess")
      .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
      existing.activate(options: [])
      NSApplication.shared.terminate(nil)
      return
    }
    model = AppModel()
    model.capture.presentFilePanel = { [weak self] panel in
      self?.runScreenshotFilePanel(panel) ?? .cancel
    }
    FeedbackRecovery.startExpiry(app: model)
    installEditingMenu()
    model.onClearWorkspaceDrafts = { [weak self] in
      guard let self else { return }
      self.rewriteWindow?.close()
      self.rewriteWindow = nil
      self.closeScreenshotEditor()
      try FeedbackRecovery.clearAll(app: self.model)
    }
    model.openSelectionRewrite = { [weak self] in self?.rewriteSelection() }
    model.openResult = { [weak self] in self?.openResult() }
    model.openStudio = { [weak self] in self?.presentStudio() }
    model.canEnterStudio = { [weak self] in self?.screenshotWindow == nil }
    model.hideStudioForCapture = { [weak self] in
      guard let self else { return }
      self.returnToStudio = self.studioWindow?.isKeyWindow == true
      if self.returnToStudio { self.studioWindow?.orderOut(nil) }
    }
    model.restoreStudioAfterCapture = { [weak self] in self?.resumeStudio() }
    model.openSettings = { [weak self] in self?.openSettings() }
    model.showHUD = { [weak self] in self?.showHUD() }
    model.hideHUD = { [weak self] in self?.hud?.hide() }
    model.hideHUDImmediately = { [weak self] in self?.hud?.hide(immediately: true) }
    model.hideWindows = { [weak self] in
      guard let self else { return }
      self.resultWindow?.orderOut(nil)
      if self.model.showingWorkspaceSettings { self.studioWindow?.orderOut(nil) }
      self.closeScreenshotEditor()
    }
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = statusItem.button {
      let icon = TessMenuBarIconHost(app: model)
      icon.translatesAutoresizingMaskIntoConstraints = false
      button.addSubview(icon)
      NSLayoutConstraint.activate([
        icon.centerXAnchor.constraint(equalTo: button.centerXAnchor),
        icon.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        icon.widthAnchor.constraint(equalToConstant: 22),
        icon.heightAnchor.constraint(equalToConstant: 22)
      ])
      menuBarIcon = icon
    }
    statusItem.button?.toolTip = "Tess · " + model.tr("苔丝", "Voice input")
    statusItem.button?.setAccessibilityLabel("Tess")
    statusItem.button?.target = self
    statusItem.button?.action = #selector(openMenu)
    #if TESS_INTERNAL_CHECKS
    if CommandLine.arguments.contains("--smoke-test") {
      let preview = ProcessInfo.processInfo.environment["TESS_PREVIEW_SCREEN"] ?? "result"
      if preview == "settings" {
        model.settingsSection = .about
        openSettings()
      } else if preview == "hud" {
        model.status = model.tr("隔离显示检查 · 未开始录音", "Isolated display check · Not recording")
        showHUD()
      } else if preview == "capture-permission" {
        model.finishCaptureFailure(.permissionRequired)
      } else if preview == "menubar" {
        // The isolated check renders only Tess's own status button.
      } else { openResult() }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
        guard let self else { return }
        let window = preview == "settings" ? self.studioWindow : ["hud", "capture-permission"].contains(preview) ? self.hud?.window : self.resultWindow
        if preview == "menubar", let button = self.statusItem.button {
          let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
          precondition(button.hitTest(center) === button, "The animated icon must leave menu clicks on the original button")
          precondition(self.menuBarIcon?.acceptsFirstResponder == false)
          print("Tess status button hit testing and non-focus behavior passed.")
        }
        let view: NSView? = preview == "menubar" ? self.statusItem.button : window?.contentView
        if let path = ProcessInfo.processInfo.environment["TESS_PREVIEW_PATH"], let view,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
          view.cacheDisplay(in: view.bounds, to: bitmap)
          try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        NSApplication.shared.terminate(nil)
      }
    } else if !model.preferences.completedOnboarding { openResult() }
    #else
    if !model.preferences.completedOnboarding { openResult() }
    #endif
  }

  func applicationWillTerminate(_ notification: Notification) { model?.shutdown(); hud?.hide(immediately: true); menuBarIcon?.stop() }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let model else { return .terminateNow }
    if !model.studio.flush() || model.unsavedTake != nil || model.studioEditorDirty || model.recordingToStudio {
      presentStudio()
      let alert = NSAlert()
      alert.messageText = model.tr("工作台里还有未保存的内容", "There is unsaved work in Studio")
      alert.informativeText = model.tr("退出会丢失未保存的修改或口述。请先结束录音，保存修改或复制文字。", "Quitting will lose unsaved changes or dictation. Finish recording, save your edits or copy the text first.")
      alert.addButton(withTitle: model.tr("返回工作台", "Return to Studio"))
      alert.addButton(withTitle: model.tr("放弃并退出", "Discard and quit"))
      return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    return .terminateNow
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    #if TESS_INTERNAL_CHECKS
    return CommandLine.arguments.contains("--hud-preview")
    #else
    return false
    #endif
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    guard model != nil else { return false }
    if choosingScreenshotFile { return true }
    if model.preferences.completedOnboarding {
      if screenshotWindow == nil { model.showStudio() }
    } else { openResult() }
    return true
  }

  private func installEditingMenu() {
    let main = NSMenu()
    let applicationItem = NSMenuItem()
    let application = NSMenu(title: "Tess")
    let settings = application.addItem(withTitle: model.tr("设置…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
    settings.target = self
    application.addItem(.separator())
    application.addItem(withTitle: model.tr("退出 Tess", "Quit Tess"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    applicationItem.submenu = application
    main.addItem(applicationItem)
    let windowMenu = NSMenuItem()
    let windowCommands = NSMenu(title: model.tr("窗口", "Window"))
    windowCommands.addItem(withTitle: model.tr("关闭窗口", "Close window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowCommands.addItem(withTitle: model.tr("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.submenu = windowCommands
    main.addItem(windowMenu)
    let editItem = NSMenuItem(title: model.tr("编辑", "Edit"), action: nil, keyEquivalent: "")
    let edit = NSMenu(title: editItem.title)
    edit.addItem(withTitle: model.tr("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
    let redo = edit.addItem(withTitle: model.tr("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    edit.addItem(withTitle: model.tr("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: model.tr("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: model.tr("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: model.tr("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = edit
    main.addItem(editItem)
    NSApplication.shared.mainMenu = main
  }

  @objc private func openMenu() {
    let menu = NSMenu()
    menu.autoenablesItems = false
    @discardableResult func item(_ title: String, _ selector: Selector, _ symbol: String,
                                 key: ShortcutAction? = nil, enabled: Bool = true) -> NSMenuItem {
      let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
      entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      if let key, let shortcut = model.preferences.activeBindings[key] {
        let label = NSMutableAttributedString(string: title + "    ")
        label.append(NSAttributedString(string: shortcut.label, attributes: [
            .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ]))
        entry.attributedTitle = label
      }
      entry.target = self
      entry.isEnabled = enabled
      menu.addItem(entry)
      return entry
    }
    if model.preferences.completedOnboarding {
      item(model.tr("工作台", "Studio"), #selector(showStudio), "rectangle.split.3x1", key: .studio, enabled: model.phase != .capturing)
      if !model.busy {
        item(model.tr("口述到工作台", "Dictate to Studio"), #selector(dictateToStudio), "waveform.badge.plus", key: .studioVoice, enabled: model.activePanelDictation == nil)
      }
      menu.addItem(.separator())
    }
    if model.busy {
      if model.isRecording { item(model.tr("停止录音", "Stop recording"), #selector(toggleRecording), "stop.circle.fill") }
      else { menu.addItem(.sectionHeader(title: model.hudSnapshot.title)) }
      item(model.tr("取消当前操作", "Cancel current action"), #selector(cancelSession), "xmark.circle")
    } else {
      item(model.tr("语音输入", "Dictate"), #selector(toggleRecording), "waveform", key: .record)
      for (index, mode) in [TextMode.custom1, .custom2].enumerated() {
        let title = model.modeTitle(mode)
        let entry = item(title, #selector(recordWithPrompt(_:)), index == 0 ? "1.circle" : "2.circle",
                         key: index == 0 ? .custom1 : .custom2)
        entry.tag = index
      }
    }
    menu.addItem(.separator())
    item(model.tr("语音修改选区", "Rewrite selection"), #selector(rewriteSelection), "text.cursor", key: .rewriteSelection, enabled: rewriteWindow?.inUse == true || (!model.busy && model.activePanelDictation == nil && screenshotWindow == nil))
    item(model.tr("选区截图", "Capture selection"), #selector(screenshot), "viewfinder", key: .screenshot, enabled: !model.busy)
    item(model.tr("恢复截图反馈草稿", "Restore screenshot feedback"), #selector(restoreFeedback), "arrow.counterclockwise", enabled: !model.busy && model.activePanelDictation == nil)
    item(model.tr("最近结果", "Latest result"), #selector(latestResult), "clock.arrow.circlepath", key: .result, enabled: !model.busy)
    item(model.manualText.isEmpty ? model.tr("粘贴文字整理", "Edit pasted text") : model.tr("继续文字草稿", "Resume draft"),
         #selector(manualText), "doc.on.clipboard", enabled: !model.busy)
    if model.preferences.completedOnboarding {
      let snippets = item(model.tr("常用片段", "Snippets"), #selector(openSnippets), "text.badge.plus", enabled: !model.busy)
      if !model.snippets.isEmpty {
        let list = NSMenu()
        list.addItem(.sectionHeader(title: model.tr("点击复制", "Click to copy")))
        for snippet in model.snippets {
          let row = list.addItem(withTitle: snippet.name, action: #selector(copySnippet(_:)), keyEquivalent: "")
          row.representedObject = snippet.id
          row.target = self
        }
        list.addItem(.separator())
        list.addItem(withTitle: model.tr("管理片段…", "Manage snippets…"), action: #selector(openSnippets), keyEquivalent: "").target = self
        snippets.submenu = list
      }
      let projects = model.vocabularyProjects
      if !projects.projects.isEmpty {
        let title = projects.selected?.name ?? model.tr("默认词库", "Default vocabulary")
        let entry = item(model.tr("词库 · ", "Vocabulary · ") + String(title.prefix(20)), #selector(openVocabulary), "character.book.closed")
        let list = NSMenu()
        func addProject(_ name: String, id: UUID?, enabled: Bool) {
          let label = enabled ? name : name + model.tr("（已停用）", " (off)")
          let row = list.addItem(withTitle: label, action: #selector(switchVocabulary(_:)), keyEquivalent: "")
          row.target = self
          row.representedObject = id
          row.state = id == projects.selectedID ? .on : .off
        }
        addProject(model.tr("默认词库", "Default vocabulary"), id: nil, enabled: model.preferences.speechVocabulary?.enabled == true)
        for project in projects.projects { addProject(project.name, id: project.id, enabled: project.vocabulary.enabled) }
        list.addItem(.separator())
        list.addItem(withTitle: model.tr("管理词库…", "Manage vocabulary…"), action: #selector(openVocabulary), keyEquivalent: "").target = self
        entry.submenu = list
      }
    }
    menu.addItem(.separator())
    if !model.preferences.completedOnboarding { item(model.tr("继续设置 Tess…", "Continue setup…"), #selector(openResult), "checklist") }
    item(model.tr("设置…", "Settings…"), #selector(openSettings), "gearshape")
    item(model.tr("退出 Tess", "Quit Tess"), #selector(quit), "power")
    statusItem.menu = menu
    statusItem.button?.performClick(nil)
    statusItem.menu = nil
  }
  @objc private func cancelSession() { model.cancel() }
  @objc private func showStudio() { model.showStudio() }
  @objc private func dictateToStudio() { model.toggleStudioVoice() }
  private func resumeStudio() {
    if returnToStudio { presentWorkspace() }
  }
  private func presentStudio() {
    model.showingWorkspaceSettings = false
    presentWorkspace()
  }
  private func presentWorkspace() {
    returnToStudio = false
    closeScreenshotEditor()
    let title = "Tess · " + model.tr("工作台", "Studio")
    if studioWindow == nil {
      let panel = window(title: title, size: NSSize(width: 1160, height: 746))
      let view = NSHostingView(rootView: WorkspaceView(app: model))
      view.sizingOptions = []
      panel.contentView = view
      panel.minSize = NSSize(width: 900, height: 620)
      panel.setFrameAutosaveName("TessV2.Studio")
      panel.delegate = self
      studioWindow = panel
    }
    studioWindow?.title = title
    if studioWindow?.isMiniaturized == true { studioWindow?.deminiaturize(nil) }
    studioWindow?.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender !== studioWindow || model.studio.flush()
  }
  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window === studioWindow else { return }
    window.contentView = nil
    studioWindow = nil
    returnToStudio = false
  }
  @objc private func openSnippets() { model.showSettings(.snippets) }
  @objc private func openVocabulary() { model.showSettings(.vocabulary) }
  @objc private func copySnippet(_ sender: NSMenuItem) {
    guard !model.busy, let id = sender.representedObject as? UUID, let snippet = model.snippets.first(where: { $0.id == id }),
          model.delivery.copyText(snippet.text) else { NSSound.beep(); return }
  }
  @objc private func switchVocabulary(_ sender: NSMenuItem) {
    var next = model.vocabularyProjects
    next.selectedID = sender.representedObject as? UUID
    if !model.saveProjects(next) { openVocabulary() }
  }
  @objc private func latestResult() { model.showResult() }
  @objc private func recordWithPrompt(_ sender: NSMenuItem) { model.startRecording(mode: sender.tag == 0 ? .custom1 : .custom2) }
  @objc private func toggleRecording() { model.isRecording ? model.stopRecording() : model.startRecording() }
  @objc private func rewriteSelection() {
    if let rewriteWindow, rewriteWindow.inUse { rewriteWindow.resume(); return }
    guard !model.busy, model.activePanelDictation == nil, screenshotWindow == nil else { return }
    let window = SelectionRewriteWindow(app: model)
    rewriteWindow = window
    window.begin()
  }
  @objc private func restoreFeedback() { FeedbackRecovery.open(app: model) }
  @objc private func screenshot() { model.takeScreenshot() }
  @objc private func manualText() { model.newText() }
  @objc private func quit() { NSApplication.shared.terminate(nil) }

  @objc private func openResult() {
    if !model.showingManualInput, model.isImageOnlyResult, let url = model.imageURL {
      openScreenshotEditor(url)
      return
    }
    closeScreenshotEditor()
    if resultWindow == nil {
      resultWindow = window(title: "Tess · " + model.tr("最近结果", "Latest result"), size: NSSize(width: 760, height: 690))
      let view = NSHostingView(rootView: ResultView(app: model))
      view.sizingOptions = []
      resultWindow?.contentView = view
      resultWindow?.setFrameAutosaveName("TessV2.Result")
    }
    resultWindow?.title = "Tess · " + model.tr("最近结果", "Latest result")
    resultWindow?.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
  }
  private func openScreenshotEditor(_ url: URL) {
    if let window = screenshotWindow, window.representedURL == url {
      window.makeKeyAndOrderFront(nil)
      NSApplication.shared.activate(ignoringOtherApps: true)
      return
    }
    let placement = model.capture.placement.flatMap { $0.imageURL == url ? $0 : nil }
    hideScreenshotWindows()
    resultWindow?.orderOut(nil)
    guard let screen = NSScreen.screens.first(where: { $0.frame == placement?.screenFrame })
      ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
      model.capture.releaseScreenSnapshots()
      return
    }
    let selection: CGRect
    if let placement, placement.screenFrame == screen.frame {
      selection = placement.frame
    } else {
      let available = screen.visibleFrame.insetBy(dx: 20, dy: 20)
      let imageSize = NSImage(contentsOf: url)?.size ?? NSSize(width: 480, height: 320)
      let scale = min(1, available.width / max(1, imageSize.width), available.height / max(1, imageSize.height))
      let size = NSSize(width: max(1, imageSize.width * scale), height: max(1, imageSize.height * scale))
      selection = NSRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                         width: size.width, height: size.height)
    }
    for other in NSScreen.screens where other != screen {
      let dimmer = FloatingPanel(contentRect: other.frame, styleMask: .borderless, backing: .buffered, defer: false)
      dimmer.backgroundColor = .clear
      dimmer.isOpaque = false
      dimmer.hasShadow = false
      dimmer.isReleasedWhenClosed = false
      dimmer.level = .screenSaver
      dimmer.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      let view = NSHostingView(rootView: ScreenshotBackdropView(
        image: placement?.screens.first(where: { $0.frame == other.frame })?.image, size: other.frame.size))
      view.sizingOptions = []
      dimmer.contentView = view
      screenshotDimmingWindows.append(dimmer)
      dimmer.orderFrontRegardless()
    }
    let window = ScreenshotWindow(frame: screen.frame, onCancel: { [weak self] in self?.cancelScreenshotEditor() })
    window.representedURL = url
    let rect = CGRect(x: selection.minX - screen.frame.minX, y: screen.frame.maxY - selection.maxY,
                      width: selection.width, height: selection.height)
    let view = NSHostingView(rootView: ScreenshotEditorView(app: model, imageURL: url,
      onComplete: { [weak self] in self?.model.completeScreenshotEditing(); self?.resumeStudio() },
      onCancel: { [weak self] in self?.cancelScreenshotEditor() },
      selectionRect: rect, screenSize: screen.frame.size,
      background: placement?.screens.first(where: { $0.frame == screen.frame })?.image))
    view.sizingOptions = []
    window.contentView = view
    screenshotWindow = window
    window.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
    model.capture.releaseScreenSnapshots()
  }

  private func hideScreenshotWindows() {
    restoreScreenshotAfterFilePanel = false
    screenshotWindow?.orderOut(nil)
    screenshotWindow?.contentView = nil
    screenshotWindow = nil
    for window in screenshotDimmingWindows { window.orderOut(nil); window.contentView = nil }
    screenshotDimmingWindows = []
  }

  private func closeScreenshotEditor() {
    hideScreenshotWindows()
    model?.capture.releaseScreenSnapshots()
  }
  private func cancelScreenshotEditor() {
    closeScreenshotEditor()
    resumeStudio()
  }

  private func runScreenshotFilePanel(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
    guard !choosingScreenshotFile else { return .cancel }
    guard let editor = screenshotWindow else { return panel.runModal() }
    choosingScreenshotFile = true
    // The native file panel has its own system window. Hide every overlay
    // without clearing the editor's selection, markings, or undo history.
    editor.orderOut(nil)
    for dimmer in screenshotDimmingWindows { dimmer.orderOut(nil) }
    let response = panel.runModal()
    choosingScreenshotFile = false
    if screenshotWindow === editor {
      restoreScreenshotAfterFilePanel = true
      showScreenshotAfterFilePanelIfActive()
    }
    return response
  }

  private func showScreenshotAfterFilePanelIfActive() {
    guard restoreScreenshotAfterFilePanel, NSApp.isActive, let editor = screenshotWindow else { return }
    restoreScreenshotAfterFilePanel = false
    for dimmer in screenshotDimmingWindows { dimmer.orderFrontRegardless() }
    editor.makeKeyAndOrderFront(nil)
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    showScreenshotAfterFilePanelIfActive()
  }

  func applicationDidResignActive(_ notification: Notification) {
    guard !choosingScreenshotFile, !restoreScreenshotAfterFilePanel else { return }
    model?.capture.cancel()
    closeScreenshotEditor()
  }

  @objc private func openSettings() {
    guard !choosingScreenshotFile else { return }
    model.showingWorkspaceSettings = true
    presentWorkspace()
  }
  private struct WorkspaceView: View {
    let app: AppModel

    var body: some View {
      ZStack {
        // Keep the workspace alive so returning preserves its navigation and editor state.
        if app.preferences.completedOnboarding {
          StudioView(app: app)
            .opacity(app.showingWorkspaceSettings ? 0 : 1)
            .allowsHitTesting(!app.showingWorkspaceSettings)
            .accessibilityHidden(app.showingWorkspaceSettings)
            .disabled(app.showingWorkspaceSettings)
        }
        if app.showingWorkspaceSettings {
          SettingsView(app: app, backToStudio: app.preferences.completedOnboarding ? { app.showStudio() } : nil)
        }
      }
    }
  }
  private func window(title: String, size: NSSize) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = title
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.backgroundColor = SettingsTheme.backgroundColor
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: size.width - 80, height: 560)
    window.center()
    return window
  }
  private func showHUD() {
    guard !model.isPracticing else { return }
    if hud == nil { hud = HUDWindowController() }
    hud?.show(app: model)
  }
}

final class FloatingPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

