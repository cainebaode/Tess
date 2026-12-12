import AppKit
import AVFoundation
import Observation

enum SessionPhase: Equatable {
  case idle, loading, recording, transcribing, processing, delivering, capturing, selectingTarget
}

@MainActor @Observable final class AppModel {
  enum WorkspacePage { case studio, result, settings }
  var preferences: AppPreferences
  var recent: SavedResult?
  var draft: SavedResult?
  var phase: SessionPhase = .idle
  var status = ""
  private(set) var liveTranscript = ""
  var hudFeedback: HUDPhase = .completed
  var hudScreenID: CGDirectDisplayID?
  var hudSessionID: UUID? { sessionID }
  var storageNotice: String?
  // Pending paste edits have a different lifetime from speech and screenshot results.
  private var manualDraft: SavedResult?
  private static let manualFile = "manual-draft.json"
  var manualText = ""
  var showingManualInput = false
  private(set) var isPracticing = false
  private(set) var practiceTranscript = ""
  var settingsSection: SettingsSection = .overview
  var workspacePage: WorkspacePage = .studio
  let configurations: APIConfigurationStore
  let asr: ASRService
  var activePanelDictation: PanelDictation?
  let recorder = AudioRecorder()
  let hotkeys = HotkeyService()
  let capture: CaptureService
  let delivery: DeliveryService
  let textService = TextService()
  let directory: URL
  @ObservationIgnored private let localStore: LocalStore
  @ObservationIgnored private var pendingCaptureDeletions: Set<String> = []
  var storageRecoveryAvailable: Bool { localStore.hasRecoveryFiles || configurations.hasRecoveryFiles }
  var librarySaveFailed: Bool {
    localStore.failedWrites.contains(Self.projectsFile) || localStore.failedWrites.contains(Self.snippetsFile)
  }
  var onClearWorkspaceDrafts: (() throws -> Void)?
  var openSelectionRewrite: (() -> Void)?
  var openResult: (() -> Void)?
  var openScreenshotForEditing: ((URL) -> Void)?
  var openSettings: (() -> Void)?
  let studio: StudioStore
  var openStudio: (() -> Void)?
  var canEnterStudio: (() -> Bool)?
  var hideWorkspaceForCapture: (() -> Void)?
  var restoreWorkspaceAfterCapture: (() -> Void)?
  struct StudioTake {
    let documentID: UUID?
    let replacing: StudioBlock?
  }
  private var studioTake: StudioTake?
  var unsavedTake: String?
  var studioEditorDirty = false
  var recordingToStudio: Bool { busy && studioTake != nil && captureFailure == nil }
  var showHUD: (() -> Void)?
  @ObservationIgnored var isReadingHUD = false
  var hideHUD: (() -> Void)?
  var hideHUDImmediately: (() -> Void)?
  var hideWindows: (() -> Void)?
  private var task: Task<Void, Never>?
  private var liveTranscriptionTask: Task<Void, Never>?
  private var liveTranscriptionUnavailable = false
  private var processingAutomatic = false
  private var heardSpeech = false
  private var sessionID: UUID?
  private var target: DeliveryService.Target? { willSet { target?.stopTracking() } }
  private var pendingInsertion: String?
  private var cleanupTimer: Timer?
  private var interruptedObservers: [NSObjectProtocol] = []
  private var snapshot: AppPreferences?
  private static let projectsFile = "vocabulary-projects.json"
  private static let snippetsFile = "voice-snippets.json"
  private(set) var vocabularyProjects = VocabularyProjects()
  private(set) var snippets: [VoiceSnippet] = []
  @ObservationIgnored private var recordingSnippets: [VoiceSnippet] = []
  var currentVocabulary: SpeechVocabulary {
    vocabularyProjects.selected?.vocabulary ?? preferences.speechVocabulary ?? SpeechVocabulary()
  }
  private var speechPrompt = SpeechPromptSnapshot(context: nil, memoryIDs: [], omittedCount: 0)
  private var speechTargetID: String?
  private var speechTargetName: String?
  private(set) var speechMemories: [SpeechMemory] = []
  private(set) var learningReview: SpeechLearningReview?
  private(set) var learningNotice = ""
  private(set) var lastRememberedMemoryID: UUID?
  private(set) var speechPromptOmittedCount = 0
  @ObservationIgnored private var learningTask: Task<Void, Never>?
  @ObservationIgnored private var learningIgnored: Set<String> = []
  @ObservationIgnored private var speechObservation: SpeechInputObservation?
  @ObservationIgnored private var speechObservationID: UUID?
  private var snapshotConfig: APIConfiguration?
  private var snapshotKey: String?
  private var retryAudio: RecordedAudio?
  private var isLocalPreview = false
  private var sessionImageName: String?
  private var captureFailure: CaptureService.Failure?
  private var retryExpiry: Task<Void, Never>?
  private var statusHUDTask: Task<Void, Never>?
  private var recordingLatched = false
  @ObservationIgnored private var recordKeyGesture = RecordKeyGesture()
  @ObservationIgnored private var activeRecordAction: ShortcutAction?
  var canRetryTranscription: Bool { retryAudio != nil && !busy }
  var canRetryStudioTake: Bool { canRetryTranscription && studioTake != nil }

  var result: SavedResult? { draft ?? recent }
  var isImageOnlyResult: Bool {
    guard let result, result.imageName != nil else { return false }
    return result.original.isEmpty && result.output.isEmpty && (result.candidate?.isEmpty ?? true)
  }
  var busy: Bool { phase != .idle }
  var isRecording: Bool { phase == .recording }
  var isTextProcessing: Bool { phase == .processing && pendingInsertion == nil }
  var activeMode: TextMode { busy ? (snapshot?.textMode ?? preferences.textMode) : preferences.textMode }
  var activeRecognitionLanguage: String { snapshot?.recognitionLanguage ?? preferences.recognitionLanguage }
  private var recordingHint: String {
    if studioTake != nil {
      let key = preferences.activeBindings[.studioVoice]?.label
      return key.map { tr("再按 \($0) 结束 · Esc 取消", "Press \($0) to finish · Esc cancels") }
        ?? tr("点击停止，保存到工作台 · Esc 取消", "Stop to save to Studio · Esc cancels")
    }
    guard activeRecordAction != nil else { return tr("说完后点击停止 · Esc 取消", "Press Stop when done · Esc cancels") }
    let settings = snapshot ?? preferences
    if recordingLatched || !settings.holdToRecord {
      return tr("再按一次结束 · Esc 取消", "Press again to finish · Esc cancels")
    }
    return tr("松开快捷键结束 · Esc 取消", "Release your shortcut to finish · Esc cancels")
  }
  var hudSnapshot: HUDSnapshot {
    if phase == .idle, hudFeedback == .copied, isImageOnlyResult {
      return HUDSnapshot(phase: .copied, title: tr("图片已复制", "Image copied"),
                         subtitle: tr("按 ⌘V 粘贴", "Paste with ⌘V"), isEnglish: !preferences.language.usesChinese,
                         includesEditing: false, canShowResult: false)
    }
    let state: HUDPhase
    let title: String
    let detail: String
    switch phase {
    case .loading:
      state = .preparing; title = status
      detail = tr("就绪后即可说话 · Esc 取消", "Speak when ready · Esc cancels")
    case .recording:
      state = .recording; title = studioTake == nil ? tr("正在听", "Listening") : tr("口述到工作台", "Dictating to Studio")
      detail = liveTranscriptionUnavailable
        ? tr("实时转录暂不可用，录音仍在继续；结束后识别完整内容。", "Live preview unavailable. Recording continues; the full audio will be transcribed when you stop.")
        : recorder.elapsed >= 270 ? status : recordingHint
    case .transcribing:
      state = .transcribing; title = tr("正在识别", "Transcribing")
      detail = tr("录下的声音在本机处理", "Audio is processed on this Mac")
    case .processing:
      state = .processing; title = tr("正在整理文字", "Editing text")
      detail = snapshotConfig.map { tr("文字发送至 ", "Text sent to ") + $0.receiver }
        ?? tr("保留原文，检查整理服务", "Keeping the original; checking the text service")
    case .delivering:
      state = .delivering; title = tr("正在输出", "Delivering text")
      detail = tr("核对本次输入位置", "Checking this session’s input position")
    case .selectingTarget:
      state = .selectingTarget; title = tr("选择输入位置", "Choose an input position"); detail = status
    case .capturing:
      state = .preparing; title = tr("选区截图", "Capture selection"); detail = status
    case .idle:
      state = hudFeedback
      if let captureFailure {
        title = captureFailure == .permissionRequired ? tr("截图需要屏幕权限", "Screen permission needed") : tr("截图未完成", "Screenshot failed")
      } else { switch hudFeedback {
      case .copied: title = tr("已复制文字", "Text copied")
      case .failed: title = tr("暂时未能完成", "Couldn’t finish")
      case .cancelled: title = tr("已取消", "Cancelled")
      default: title = studioTake == nil ? tr("文字已准备好", "Text is ready") : tr("已加入工作台", "Saved to Studio")
      } }
      detail = status
    }
    return HUDSnapshot(phase: state, title: title, subtitle: detail,
                       mode: captureFailure != nil ? "" : studioTake != nil ? tr("仅本机", "Local") : modeTitle(snapshot?.textMode ?? .raw, settings: snapshot),
                       elapsed: recorder.elapsed, levels: recorder.levelHistory, isSilent: recorder.isQuiet,
                       canRetry: state == .failed && (studioTake == nil || unsavedTake == nil), isEnglish: !preferences.language.usesChinese,
                       includesEditing: (snapshot?.textMode ?? preferences.textMode) != .raw
                         || snapshot?.correctsContext(for: snapshot?.textMode ?? .raw) == true,
                       canShowResult: captureFailure == nil && (studioTake != nil || result != nil),
                       confirmTitle: target == nil ? tr("确认位置", "Confirm destination") : tr("确认粘贴", "Confirm paste"),
                       retryTitle: captureFailure != nil ? tr("重试截图", "Retry capture") : canRetryTranscription ? tr("重试识别", "Retry") : tr("再试一次", "Try again"),
                       settingsTitle: captureFailure == .permissionRequired ? tr("打开设置", "Open Settings") : nil,
                       transcript: captureFailure == nil && (phase != .idle || hudFeedback != .cancelled) ? liveTranscript : "",
                       sessionID: sessionID, hasHeardSpeech: heardSpeech,
                       canUseOriginal: isTextProcessing && draft?.original.isEmpty == false,
                       livePreviewUnavailable: liveTranscriptionUnavailable, fixedBrandColor: preferences.fixedBrandColor == true,
                       studio: studioTake != nil && captureFailure == nil)
  }
  var selectedTargetName: String? { target?.applicationName }
  var imageURL: URL? {
    guard let name = result?.imageName, isCaptureName(name) else { return nil }
    return capture.capturesDirectory.appendingPathComponent(name)
  }

  init() {
    #if TESS_INTERNAL_CHECKS
    if let custom = ProcessInfo.processInfo.environment["TESS_DATA_DIRECTORY"] {
      directory = URL(fileURLWithPath: custom, isDirectory: true)
    } else {
      directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tess", isDirectory: true)
    }
    #else
    directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tess", isDirectory: true)
    #endif
    let store = LocalStore(directory: directory)
    localStore = store
    delivery = DeliveryService(diagnosticURL: directory.appendingPathComponent("Diagnostics/input.json"))
    var loadedPreferences = AppPreferences()
    if case .value(let value) = store.read(AppPreferences.self, name: "preferences.json") { loadedPreferences = value }
    loadedPreferences.migrate()
    preferences = loadedPreferences
    studio = StudioStore(directory: directory, chinese: loadedPreferences.language.usesChinese)
    if case .value(let projects) = store.read(VocabularyProjects.self, name: Self.projectsFile, validating: \.isValid) {
      vocabularyProjects = projects
    }
    if case .value(let items) = store.read([VoiceSnippet].self, name: Self.snippetsFile, validating: VoiceSnippet.validLibrary) {
      snippets = items
    }
    if case .value(let memories) = store.read([SpeechMemory].self, name: SpeechLearning.fileName) {
      speechMemories = memories.filter(\.isValid)
    }
    if case .value(let value) = store.read(SavedResult?.self, name: "recent.json") { recent = value }
    if case .value(let value) = store.read(SavedResult?.self, name: "draft.json") { draft = value }
    configurations = APIConfigurationStore(storageDirectory: directory)
    asr = ASRService(modelsDirectory: directory.appendingPathComponent("Models", isDirectory: true))
    capture = CaptureService(capturesDirectory: directory.appendingPathComponent("Captures", isDirectory: true))
    if let selected = preferences.asrModel { asr.selectedModel = selected }
    settingsSection = .overview
    recorder.selectedDeviceID = preferences.microphoneID
    if configurations.current?.testStatus != .passed { preferences.textMode = .raw }
    persist(preferences, name: "preferences.json")
    if case .value(let value) = store.read(SavedResult?.self, name: Self.manualFile) {
      manualDraft = value
    }
    // Migrate only after the separate copy has reached disk.
    if let old = draft, old.origin == "manual-draft" {
      if old.createdAt > (manualDraft?.createdAt ?? .distantPast) { manualDraft = old }
      if persist(manualDraft, name: Self.manualFile) {
        draft = nil
        persistResult()
      }
    }
    cleanupExpired()
    manualText = manualDraft?.original ?? ""
    cleanupTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.cleanupExpired() }
    }
    hotkeys.register(preferences.activeBindings)
    hotkeys.onPress = { [weak self] action, time in
      guard let self, NSApp?.modalWindow == nil else { return }
      switch action {
      case .record, .custom1, .custom2:
        self.handleRecordKey(action, pressed: true, at: time)
      case .rewriteSelection: self.openSelectionRewrite?()
      case .studio: if self.canEnterStudio?() != false { self.showStudio() }
      case .studioVoice: self.toggleStudioVoice()
      case .screenshot: self.takeScreenshot()
      case .result: self.showResult()
      case .recordLight, .recordList, .recordPolish: break
      }
    }
    hotkeys.onRelease = { [weak self] action, time in
      guard let self, action.recordMode != nil else { return }
      self.handleRecordKey(action, pressed: false, at: time)
    }
    hotkeys.onCancel = { [weak self] in self?.cancel() }
    hotkeys.onRecordInterrupt = { [weak self] action in
      guard let self, self.activeRecordAction == action,
            self.phase == .loading || self.phase == .recording else { return }
      self.cancel()
    }
    recorder.onLimit = { [weak self] in self?.stopRecording() }
    recorder.onWarning = { [weak self] in self?.status = self?.tr("已录音 4 分 30 秒，即将达到上限。", "4:30 recorded. The five-minute limit is approaching.") ?? "" }
    recorder.onError = { [weak self] error in
      guard let self else { return }
      if self.phase == .recording { self.stopRecording() }
      self.status = error.localizedDescription
    }
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
      interruptedObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in
          self?.cancel()
          self?.hotkeys.interruptForSessionChange()
        }
      })
    }
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      interruptedObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in self?.hotkeys.refreshFn() }
      })
    }
    interruptedObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.hotkeys.refreshFn() }
    })
    delivery.startDesktopAccessibilityPreparation()
  }

  func tr(_ chinese: String, _ english: String) -> String { preferences.language.usesChinese ? chinese : english }
  func modeTitle(_ mode: TextMode, settings: AppPreferences? = nil) -> String {
    (settings ?? preferences).prompt(for: mode)?.title(chinese: preferences.language.usesChinese)
      ?? tr(mode.title, mode.englishTitle)
  }
  func savePreferences() {
    studio.chinese = preferences.language.usesChinese
    if configurations.current?.testStatus != .passed { preferences.textMode = .raw }
    preferences.asrModel = asr.selectedModel
    preferences.microphoneID = recorder.selectedDeviceID
    persist(preferences, name: "preferences.json")
  }
  @discardableResult func saveSnippets(_ items: [VoiceSnippet]) -> Bool {
    guard VoiceSnippet.validLibrary(items), persist(items, name: Self.snippetsFile) else { return false }
    snippets = items
    return true
  }
  @discardableResult func saveProjects(_ projects: VocabularyProjects) -> Bool {
    guard projects.isValid, persist(projects, name: Self.projectsFile) else { return false }
    vocabularyProjects = projects
    return true
  }
  @discardableResult func saveVocabulary(_ vocabulary: SpeechVocabulary) -> Bool {
    guard vocabulary.isValid else { return false }
    if let id = vocabularyProjects.selectedID {
      var next = vocabularyProjects
      guard let index = next.projects.firstIndex(where: { $0.id == id }) else { return false }
      next.projects[index].vocabulary = vocabulary
      return saveProjects(next)
    }
    var next = preferences
    next.speechVocabulary = vocabulary
    guard persist(next, name: "preferences.json") else { return false }
    preferences = next
    return true
  }
  @discardableResult func saveWord(_ word: SpeechWord) -> Bool {
    var vocabulary = currentVocabulary
    if let index = vocabulary.words.firstIndex(where: { $0.id == word.id }) { vocabulary.words[index] = word }
    else { vocabulary.words.append(word) }
    return saveVocabulary(vocabulary)
  }
  @discardableResult func savePromptLibrary(_ prompts: [TextPrompt]) -> Bool {
    guard !prompts.isEmpty, prompts.allSatisfy(\.isValid), Set(prompts.map(\.id)).count == prompts.count,
          [TextMode.custom1, .custom2].allSatisfy({ mode in
            preferences.prompt(for: mode).map { bound in prompts.contains { $0.id == bound.id } } == true
          }) else { return false }
    var next = preferences
    next.promptLibrary = prompts
    guard persist(next, name: "preferences.json") else { return false }
    preferences = next
    return true
  }
  @discardableResult func setPrompt(_ id: String, for mode: TextMode) -> Bool {
    guard mode.isCustom, preferences.availablePrompts.contains(where: { $0.id == id && $0.isValid }) else { return false }
    var next = preferences
    if mode == .custom1 { next.custom1PromptID = id } else { next.custom2PromptID = id }
    guard persist(next, name: "preferences.json") else { return false }
    preferences = next
    return true
  }
  func setShortcut(_ action: ShortcutAction, binding: ShortcutBinding?) -> Bool {
    guard action != .record || binding == .fn else {
      hotkeys.lastError = tr("基础语音输入固定使用 Fn。", "Basic dictation always uses Fn.")
      return false
    }
    if let binding, preferences.activeBindings.contains(where: { $0.key != action && $0.value == binding }) {
      hotkeys.lastError = tr("与 Tess 的其他快捷键重复。", "This shortcut is already used by Tess.")
      return false
    }
    let old = preferences.activeBindings[action]
    guard hotkeys.set(action, binding: binding) else {
      let error = hotkeys.lastError
      _ = hotkeys.set(action, binding: old)
      hotkeys.lastError = error
      return false
    }
    preferences.assign(binding, to: action)
    savePreferences()
    return true
  }
  func showResult() { cleanupExpired(); showingManualInput = false; openResult?() }
  func showSettings(_ section: SettingsSection) { settingsSection = section; openSettings?() }

  func showStudio() {
    guard preferences.completedOnboarding else { openResult?(); return }
    guard phase != .capturing else { return }
    openStudio?()
  }

  @discardableResult func addToStudio(kind: StudioBlock.Kind, text: String, image: CGImage? = nil) -> Bool {
    guard !busy, preferences.completedOnboarding, studio.append(kind: kind, text: text, image: image) else { return false }
    // Let the initiating screenshot or result editor finish its button action.
    Task { @MainActor [weak self] in self?.showStudio() }
    return true
  }

  func toggleStudioVoice(replacing block: StudioBlock? = nil) {
    if recordingToStudio {
      if isRecording { stopRecording() }
      else if phase == .loading { cancel() }
      return
    }
    guard !busy, activePanelDictation == nil, canEnterStudio?() != false else { return }
    guard preferences.completedOnboarding else { openResult?(); return }
    guard unsavedTake == nil else { showStudio(); return }
    startRecording(studioTake: StudioTake(documentID: studio.selectedID, replacing: block))
  }

  // Studio dictation never targets an outside app, expands a command, calls
  // a text service or overwrites the independent latest result.
  private func saveStudioTake(_ text: String, to take: StudioTake) {
    let saved: Bool
    if studio.selectedID != take.documentID {
      saved = false
    } else if let old = take.replacing {
      if let index = studio.selected?.blocks.firstIndex(of: old), old.kind == .voice {
        saved = studio.update { $0.blocks[index].text = text }
      } else { saved = false }
    } else {
      saved = studio.append(kind: .voice, text: text)
    }
    if saved && studio.flush() {
      let name = studio.selected?.title ?? ""
      finish(name.isEmpty ? tr("已保存一段口述", "Voice note saved") : String(name.prefix(48)),
             showResult: false, showStatus: true)
    } else {
      if !saved { unsavedTake = text }
      finish(tr("请在工作台确认这段文字。", "Review this recording in Studio."),
             showResult: false, feedback: .failed)
      showStudio()
    }
  }

  private func handleRecordKey(_ shortcut: ShortcutAction, pressed: Bool, at time: TimeInterval) {
    if recordingToStudio { if pressed { showHUD?() }; return }
    guard pressed || activeRecordAction == shortcut else { return }
    let settings = busy ? (snapshot ?? preferences) : preferences
    let automatic = settings.bindings[activeRecordAction ?? shortcut]?.isFn == true
    let state: RecordKeyGesture.Phase
    switch phase { case .idle: state = .idle; case .loading: state = .loading; case .recording: state = .recording; default: state = .busy }
    let action = pressed ? recordKeyGesture.press(at: time, phase: state, automatic: automatic, hold: settings.holdToRecord)
      : recordKeyGesture.release(at: time, phase: state, automatic: automatic, hold: settings.holdToRecord)
    recordingLatched = recordKeyGesture.isLatched
    switch action {
    case .start:
      activeRecordAction = shortcut
      startRecording(mode: shortcut.recordMode)
      if !busy { recordKeyGesture.reset(); activeRecordAction = nil }
    case .stop: stopRecording()
    case .cancel: cancel()
    case .none: if pressed, busy { showHUD?() }
    }
  }

  func startRecording(mode: TextMode? = nil, attachingToScreenshot: Bool = false, localPreview: Bool = false,
                      studioTake take: StudioTake? = nil) {
    guard activePanelDictation == nil else { return }
    guard !busy else { if phase != .capturing { showHUD?() }; return }
    stopSpeechObservation()
    clearLearningReview()
    if !preferences.completedOnboarding, (preferences.onboardingStep ?? 0) < 3 {
      openResult?()
      return
    }
    let practicing = !preferences.completedOnboarding && preferences.onboardingStep == 3
    statusHUDTask?.cancel()
    captureFailure = nil
    let selectedMode = practicing ? TextMode.raw : (mode ?? .raw)
    guard !selectedMode.isCustom || preferences.prompt(for: selectedMode)?.isValid == true else {
      status = tr("请先为这个自定义快捷键选择提示词。", "Choose a prompt for this custom shortcut first.")
      showSettings(.general)
      return
    }
    guard selectedMode == .raw || configurations.current?.testStatus == .passed || preferences.correctsContext(for: selectedMode) else {
      status = tr("请先配置并测试文字服务，再使用整理快捷键。", "Configure and test a text service before using an editing shortcut.")
      hideHUD?()
      showSettings(.text)
      return
    }
    guard asr.isReady(asr.selectedModel) else {
      status = tr("请先在设置中下载一个本地语音模型。", "Download a local speech model in Settings first.")
      hideHUD?()
      showSettings(.speech)
      return
    }
    studioTake = take
    isLocalPreview = localPreview
    isPracticing = practicing
    let id = UUID()
    liveTranscript = ""
    liveTranscriptionUnavailable = false
    heardSpeech = false
    hudFeedback = .preparing
    retryAudio = nil; retryExpiry?.cancel()
    sessionID = id
    if take == nil { showingManualInput = false }
    sessionImageName = attachingToScreenshot ? result?.imageName : nil
    let binding = activeRecordAction.flatMap { preferences.bindings[$0] }
    target = take == nil && !localPreview && !isPracticing && sessionImageName == nil
      ? delivery.captureTarget(compatibilityShortcut: binding.map { ($0.keyCode, $0.modifiers) }) : nil
    hudScreenID = target?.screenID
    if !isPracticing && take == nil { hideWindows?() }
    snapshot = preferences
    snapshot?.speechVocabulary = currentVocabulary
    recordingSnippets = take == nil && selectedMode == .raw && !localPreview && !practicing && !attachingToScreenshot ? snippets : []
    snapshot?.textMode = selectedMode
    snapshot?.asrModel = asr.selectedModel
    speechTargetID = target?.applicationID
    speechTargetName = target?.applicationName
    speechPrompt = SpeechPromptSnapshot.make(vocabulary: snapshot?.speechVocabulary ?? SpeechVocabulary(),
      learningEnabled: preferences.speechLearningEnabled == true, memories: speechMemories,
      applicationID: speechTargetID, supportsHints: asr.selectedModel != .whisper)
    speechPromptOmittedCount = speechPrompt.omittedCount
    if practicing || localPreview || take != nil { snapshot?.contextCorrectionModes = [] }
    if localPreview { snapshot?.alwaysPreview = true }
    snapshotConfig = take == nil ? configurations.current.flatMap { $0.testStatus == .passed ? $0 : nil } : nil
    snapshotKey = nil
    if selectedMode != .raw || snapshot?.correctsContext(for: selectedMode) == true, let configuration = snapshotConfig {
      snapshotKey = try? configurations.apiKey(for: configuration)
    }
    phase = .loading
    status = tr("正在加载语音模型…", "Loading speech model…")
    hotkeys.enableEscape(true)
    showHUD?()
    task = Task { [weak self] in
      guard let self else { return }
      do {
        try await self.asr.prepare(model: self.snapshot?.asrModel)
        guard self.sessionID == id, !Task.isCancelled else { return }
        self.status = AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
          ? self.tr("请在系统提示中允许麦克风访问", "Allow microphone access in the system prompt")
          : self.tr("正在准备麦克风…", "Preparing microphone…")
        self.asr.setRecording(true)
        try await self.recorder.start(sessionID: id)
        guard self.sessionID == id, !Task.isCancelled else { self.recorder.cancel(sessionID: id); return }
        self.phase = .recording
        self.status = self.tr("正在聆听", "Listening")
        self.startLiveTranscription(id: id)
      } catch {
        guard self.sessionID == id else { return }
        self.finish(error.localizedDescription, showResult: false, feedback: .failed)
      }
    }
  }

  private func startLiveTranscription(id: UUID) {
    liveTranscriptionTask?.cancel()
    let language = snapshot?.recognitionLanguage ?? "auto"
    let model = snapshot?.asrModel
    let context = speechPrompt.context
    liveTranscriptionTask = Task { [weak self] in
      var failures = 0
      var offset = 0
      var completedChunks: [String] = []
      var lastSampleCount = 0
      let chunkSamples = 12 * 16_000
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
        guard let self, self.sessionID == id, self.phase == .recording else { return }
        guard let audio = self.recorder.snapshot(sessionID: id, startingAt: offset), audio.samples.count != lastSampleCount else { continue }
        lastSampleCount = audio.samples.count
        guard audio.hasSpeech else {
          if audio.samples.count == chunkSamples { offset += chunkSamples; lastSampleCount = 0 }
          continue
        }
        self.heardSpeech = true
        do {
          let partial = try await self.asr.transcribePartial(audio, sessionID: id,
                                                           language: language == "auto" ? nil : language, model: model, context: context)
          guard self.sessionID == id, self.phase == .recording, !Task.isCancelled else { return }
          let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty {
            self.liveTranscript = (completedChunks + [text]).joined(separator: " ")
            if audio.samples.count == chunkSamples {
              completedChunks.append(text)
              offset += chunkSamples
              lastSampleCount = 0
            }
          }
          failures = 0
          self.liveTranscriptionUnavailable = false
        } catch is CancellationError { return }
        catch ASRError.silence {
          if audio.samples.count == chunkSamples { offset += chunkSamples; lastSampleCount = 0 }
          continue
        }
        catch {
          guard self.sessionID == id, self.phase == .recording, !Task.isCancelled else { return }
          failures += 1
          lastSampleCount = 0
          self.liveTranscriptionUnavailable = failures >= 2
        }
      }
    }
  }

  private func stopLiveTranscription() {
    liveTranscriptionTask?.cancel()
    liveTranscriptionTask = nil
    asr.cancelPartialTranscription()
  }

  func stopRecording() {
    guard phase == .recording, let id = sessionID, let audio = recorder.stop() else { return }
    stopLiveTranscription()
    recordKeyGesture.reset()
    recordingLatched = false
    recorder.cancel()
    guard audio.hasSpeech else {
      finish(tr("未检测到有效语音，请再试一次。", "No speech detected. Try again."), showResult: false, feedback: .failed)
      return
    }
    retryAudio = audio
    retryExpiry?.cancel()
    retryExpiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(600)) } catch { return }
      self?.retryAudio = nil
      self?.recordingSnippets = []
    }
    phase = .transcribing
    status = tr("正在转写…", "Transcribing…")
    task = Task { [weak self] in
      guard let self else { return }
      do {
        let language = self.snapshot?.recognitionLanguage ?? "auto"
        let transcript = try await self.asr.transcribe(audio, sessionID: id, language: language == "auto" ? nil : language,
                                                     model: self.snapshot?.asrModel, context: self.speechPrompt.context)
        guard self.sessionID == id, !Task.isCancelled else { return }
        let original = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { self.finish(self.tr("未取得有效转写。", "No transcript was produced."), showResult: false, feedback: .failed); return }
        self.liveTranscript = original
        self.retryAudio = nil; self.retryExpiry?.cancel()
        if let take = self.studioTake { self.saveStudioTake(original, to: take); return }
        if self.isPracticing {
          self.practiceTranscript = original
          self.preferences.onboardingPracticePassed = true
          self.savePreferences()
          self.finish(self.tr("试说成功。请确认文字，再试一次外部输入。", "Practice complete. Review the text, then try another app."), showResult: true)
          return
        }
        let mode = self.snapshot?.textMode ?? .raw
        self.replaceDraft(SavedResult(original: original, output: original, imageName: self.sessionImageName,
                                      mode: mode, origin: self.sessionImageName == nil ? "voice" : "screenshot"))
        guard self.persistResult() else { self.finish(self.status, showResult: true, feedback: .failed); return }
        await self.processCurrent(id: id, automatic: true)
      } catch {
        guard self.sessionID == id else { return }
        self.finish(error.localizedDescription, showResult: false, feedback: .failed)
      }
    }
  }

  func retryTranscription() {
    guard activePanelDictation == nil, !busy, let audio = retryAudio else { return }
    stopSpeechObservation()
    statusHUDTask?.cancel()
    captureFailure = nil
    let id = UUID(); sessionID = id
    target = studioTake == nil && !isLocalPreview && sessionImageName == nil ? delivery.captureTarget() : nil
    hudScreenID = target?.screenID
    if studioTake == nil { hideWindows?() }
    if studioTake == nil { showingManualInput = false }
    phase = .transcribing
    status = tr("正在重试识别…", "Retrying transcription…")
    hotkeys.enableEscape(true); showHUD?()
    snapshotKey = snapshotConfig.flatMap { try? configurations.apiKey(for: $0) }
    task = Task { [weak self] in
      guard let self else { return }
      do {
        let language = self.snapshot?.recognitionLanguage ?? "auto"
        let transcript = try await self.asr.transcribe(audio.withSessionID(id), sessionID: id, language: language == "auto" ? nil : language,
                                                     model: self.snapshot?.asrModel, context: self.speechPrompt.context)
        guard self.sessionID == id, !Task.isCancelled else { return }
        let original = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { throw ASRError.silence }
        self.liveTranscript = original
        self.retryAudio = nil; self.retryExpiry?.cancel()
        if let take = self.studioTake { self.saveStudioTake(original, to: take); return }
        self.replaceDraft(SavedResult(original: original, output: original, imageName: self.sessionImageName,
                                      mode: self.snapshot?.textMode ?? .raw, origin: self.sessionImageName == nil ? "voice" : "screenshot"))
        guard self.persistResult() else { self.finish(self.status, showResult: true, feedback: .failed); return }
        await self.processCurrent(id: id, automatic: true)
      } catch {
        guard self.sessionID == id else { return }
        self.finish(error.localizedDescription, showResult: false, feedback: .failed)
      }
    }
  }

  func retryFromHUD() {
    guard !busy else { return }
    if captureFailure != nil { takeScreenshot() }
    else if canRetryTranscription { retryTranscription() }
    else if let take = studioTake {
      if take.documentID == studio.selectedID { toggleStudioVoice(replacing: take.replacing) }
      else { showStudio() }
    }
    else { startRecording(mode: snapshot?.textMode, attachingToScreenshot: sessionImageName != nil, localPreview: isLocalPreview) }
  }

  func processManual() {
    guard !busy else { return }
    let original = manualText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !original.isEmpty else { return }
    replaceDraft(SavedResult(original: original, output: original, mode: preferences.textMode, origin: "manual"))
    guard persistResult() else { return }
    manualDraft = nil
    manualText = ""
    persist(manualDraft, name: Self.manualFile)
    showingManualInput = false
    beginProcessing()
  }

  func reprocess() {
    guard !busy, var current = result, !current.original.isEmpty, current.origin != "snippet" else { return }
    stopSpeechObservation(); clearLearningReview()
    // Reprocessing creates model-generated text, never human recognition feedback.
    current.speechLearningExcluded = true
    current.mode = preferences.textMode
    current.output = current.original; current.candidate = nil; current.message = nil
    current.correction = nil
    replaceDraft(current)
    guard persistResult() else { return }
    beginProcessing()
  }

  private func beginProcessing() {
    studioTake = nil
    captureFailure = nil
    liveTranscript = draft?.original ?? ""
    retryAudio = nil; retryExpiry?.cancel()
    let id = UUID(); sessionID = id
    phase = .processing
    snapshot = preferences
    snapshot?.speechVocabulary = currentVocabulary
    snapshotConfig = configurations.current.flatMap { $0.testStatus == .passed ? $0 : nil }
    snapshotKey = snapshotConfig.flatMap { try? configurations.apiKey(for: $0) }
    hotkeys.enableEscape(true)
    task = Task { [weak self] in await self?.processCurrent(id: id, automatic: false) }
  }

  private func processCurrent(id: UUID, automatic: Bool) async {
    guard let current = draft else { return }
    let mode = current.mode
    processingAutomatic = automatic
    // Only a final basic dictation can expand. Check the live library too so
    // deleting or disabling a snippet also revokes a pending recording/retry.
    if automatic, current.origin == "voice", mode == .raw,
       let snippet = VoiceSnippet.match(current.original, in: recordingSnippets), snippets.contains(snippet) {
      draft?.origin = "snippet"
      draft?.output = snippet.text
      draft?.speechLearningExcluded = true
      snapshot?.contextCorrectionModes = []
      if snippet.previewFirst || preferences.alwaysPreview { snapshot?.alwaysPreview = true }
      await completeCurrent(id: id, automatic: true)
      return
    }
    // Recognition uses its original snapshot, but do not forward a revoked
    // scene, a removed word, or a newly selected project's data to a service.
    let useCorrection = snapshot?.correctsContext(for: mode) == true && preferences.correctsContext(for: mode)
    let vocabulary = snapshot?.speechVocabulary == currentVocabulary ? currentVocabulary : SpeechVocabulary()
    let correction = useCorrection ? vocabulary : nil
    if mode != .raw || correction != nil {
      phase = .processing
      status = tr("正在处理文字…", "Processing text…")
      let processed = await textService.process(current.original, mode: mode, configuration: snapshotConfig, apiKey: snapshotKey,
                                               prompts: snapshot?.textPrompts ?? TextPrompts(), prompt: snapshot?.prompt(for: mode), correction: correction)
      guard sessionID == id, !Task.isCancelled, !processed.isCancelled else { return }
      draft?.output = processed.output
      draft?.candidate = processed.candidate
      draft?.correction = processed.correction
      draft?.message = processed.error?.message ?? processed.warnings.joined(separator: "\n")
      if correction != nil, !preferences.language.usesChinese {
        if let error = processed.error {
          draft?.message = error.category == .timeout
            ? "Context correction exceeded 8 seconds; using the original."
            : "Context correction was unavailable or failed validation; using the original. Check the text service or retry."
        } else if processed.correction?.suggestions.isEmpty == false {
          draft?.message = "Review correction suggestions in the result panel; they have not been applied."
        }
      }
    }
    await completeCurrent(id: id, automatic: automatic)
  }

  private func completeCurrent(id: UUID, automatic: Bool) async {
    guard sessionID == id, !Task.isCancelled, var completed = draft else { return }
    if automatic, completed.origin == "voice", completed.speechBaseline == nil {
      completed.speechBaseline = SpeechBaseline(sessionID: id, original: completed.original, delivered: completed.output,
        mode: completed.mode.rawValue, textProcessed: snapshot?.correctsContext(for: completed.mode) == true || completed.mode != .raw,
        applicationID: speechTargetID, applicationName: speechTargetName, model: (snapshot?.asrModel ?? .qwenSmall).rawValue,
        promptSnapshotID: speechPrompt.id, promptVersion: SpeechPromptSnapshot.version)
      draft = completed
    }
    liveTranscript = completed.output
    replaceRecent(completed)
    guard persistResult() else {
      finish(tr("结果尚未保存，请先在面板复制并检查存储空间。", "The result could not be saved. Copy it from the panel and check free space."), showResult: true, feedback: .failed)
      return
    }
    let preview = !automatic || completed.imageName != nil || snapshot?.alwaysPreview == true
    if !preview {
      phase = .delivering
      status = tr("正在输出…", "Delivering text…")
      let observation = makeSpeechObservation(for: completed)
      let outcome = await delivery.deliverVoice(text: completed.output, target: target, observation: observation)
      guard sessionID == id, !Task.isCancelled else { return }
      var message = (completed.origin == "snippet" ? tr("常用片段 · ", "Snippet · ") : "") + deliveryMessage(outcome)
      if completed.message?.isEmpty == false, completed.output == completed.original {
        message = tr("本次使用原文。", "Using the original transcript. ") + message
      }
      if completed.message?.isEmpty == false { message += " " + (completed.message ?? "") }
      finish(message, showResult: outcome.isUnavailable, showStatus: true,
             feedback: outcome.isCopied ? .copied : outcome.isUnavailable ? .failed : .completed)
    } else if completed.origin == "snippet" {
      finish(tr("片段已展开，尚未输入。请检查后复制或选择输入位置。", "Snippet ready. Review, then copy or choose a destination."), showResult: true)
    } else { finish(completed.message ?? tr("结果已保留，请检查后使用。", "Result saved. Review before using."), showResult: true) }
    if completed.imageName == nil { replaceDraft(nil); persistResult() }
  }

  func useOriginal() {
    guard !busy || isTextProcessing else { return }
    if isTextProcessing {
      task?.cancel()
      let id = UUID()
      sessionID = id
      let original = draft?.original ?? ""
      draft?.output = original
      draft?.candidate = nil; draft?.correction = nil
      draft?.message = tr("已选择原文。", "Original selected.")
      phase = .delivering
      let automatic = processingAutomatic
      task = Task { [weak self] in await self?.completeCurrent(id: id, automatic: automatic) }
      return
    }
    guard var current = result else { return }
    stopSpeechObservation(); clearLearningReview()
    current.output = current.original
    current.editRevision = (current.editRevision ?? 0) + 1
    current.mode = .raw
    current.candidate = nil
    current.correction = nil
    current.message = tr("已切换为原文；已有输入请手动替换。", "Original restored. Replace any previous input manually.")
    if draft?.id == current.id { draft = current } else { recent = current }
    status = current.message ?? ""
    persistResult()
  }

  func applySuggestion(_ suggestion: TermEdit) {
    guard !busy, var current = result, current.correction?.suggestions.contains(suggestion) == true,
          ContextCorrection.occurrences(of: suggestion.source, in: current.output).count == 1,
          let range = current.output.range(of: suggestion.source) else { return }
    current.output.replaceSubrange(range, with: suggestion.replacement)
    current.correction?.suggestions.removeAll { $0 == suggestion }
    var accepted = suggestion; accepted.basis = .user
    current.correction?.edits.append(accepted)
    current.message = tr("已采用候选；已有输入请手动替换。", "Suggestion applied. Replace any previous input manually.")
    if draft?.id == current.id { draft = current } else { recent = current }
    status = current.message ?? ""
    persistResult()
  }

  func editOutput(_ text: String) {
    guard !busy else { return }
    stopSpeechObservation()
    acceptSpeechEdit(text, source: .resultPage)
  }

  var canSubmitSpeechEdit: Bool {
    preferences.speechLearningEnabled == true && !busy && result?.origin == "voice"
      && result?.speechLearningExcluded != true && result?.speechBaseline?.eligible == true
      && result.map { Date().timeIntervalSince($0.createdAt) < 86_400 } == true
  }
  var speechMemoryConflicts: Set<UUID> { SpeechLearning.conflicts(in: speechMemories) }

  func setSpeechLearning(_ enabled: Bool) {
    // Stopping collection is immediate, even if saving the preference fails.
    preferences.speechLearningEnabled = enabled
    if !enabled { stopSpeechObservation(); clearLearningReview() }
    savePreferences()
  }

  @discardableResult func submitSpeechEdit(_ text: String, resultID: UUID, revision: Int) -> Bool {
    guard canSubmitSpeechEdit, result?.id == resultID, (result?.editRevision ?? 0) == revision,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 8_000 else { return false }
    stopSpeechObservation()
    acceptSpeechEdit(text, source: .submitted)
    return true
  }

  func beginSpeechSubmission() { stopSpeechObservation() }

  private func acceptSpeechEdit(_ text: String, source: SpeechEditSource) {
    guard var current = result, current.output != text else { return }
    current.output = text
    current.editRevision = (current.editRevision ?? 0) + 1
    if draft?.id == current.id { draft = current } else { recent = current }
    persistResult()
    clearLearningReview()
    guard preferences.speechLearningEnabled == true, current.origin == "voice", current.speechLearningExcluded != true,
          let baseline = current.speechBaseline, baseline.eligible,
          Date().timeIntervalSince(current.createdAt) < 86_400 else { return }
    let resultID = current.id, revision = current.editRevision ?? 0
    learningTask = Task { [weak self] in
      if source != .inputField {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
      let differences = await Task.detached(priority: .utility) {
        SpeechDiff.differences(from: baseline.delivered, to: text)
      }.value
      guard let self, !Task.isCancelled, self.preferences.speechLearningEnabled == true,
            self.result?.id == resultID, self.result?.editRevision == revision,
            self.result?.output == text, self.result?.speechBaseline == baseline,
            self.result.map({ Date().timeIntervalSince($0.createdAt) < 86_400 }) == true else { return }
      let pending = differences.filter { !self.learningIgnored.contains($0.key)
        && !SpeechLearning.alreadyKnown($0, applicationID: baseline.applicationID, memories: self.speechMemories) }
      self.learningReview = pending.isEmpty ? nil : SpeechLearningReview(resultID: resultID, revision: revision,
        baseline: baseline, edited: text, source: source, createdAt: Date(), differences: pending)
      self.learningNotice = text == baseline.delivered ? "" : pending.isEmpty
        ? self.tr("改稿已保留；没有可确认的新听写纠正。内容改写、歧义或已记住的词不会重复提示。",
                  "Edits saved. No new recognition correction to confirm. Rewrites, ambiguous edits and known words are not suggested.") : ""
    }
  }

  @discardableResult func rememberSpeechDifference(_ difference: SpeechDifference, review: SpeechLearningReview,
                                                  allApplications: Bool = false) -> Bool {
    guard canSubmitSpeechEdit, let active = learningReview, active.resultID == review.resultID,
          active.revision == review.revision, active.differences.contains(difference),
          result?.id == review.resultID, result?.output == review.edited,
          (result?.editRevision ?? 0) == review.revision, result?.speechBaseline == review.baseline,
          Date().timeIntervalSince(review.createdAt) < 86_400,
          allApplications || review.baseline.applicationID != nil,
          SpeechDiff.differences(from: review.baseline.delivered, to: review.edited).contains(where: {
            $0.key == difference.key && $0.range == difference.range
          }) else { return false }
    let memory = SpeechMemory(mistaken: difference.mistaken, spelling: difference.spelling,
      applicationID: review.baseline.applicationID, applicationName: review.baseline.applicationName,
      allApplications: allApplications, confirmedAt: Date(), source: review.source, resultID: review.resultID)
    if speechMemories.contains(where: { $0.mistaken == memory.mistaken && $0.spelling == memory.spelling && $0.sameScope(as: memory) }) {
      ignoreSpeechDifference(difference); return true
    }
    guard speechMemories.count < SpeechLearning.limit else {
      learningNotice = tr("已达到 50 条，请先在语音识别设置中管理已学习内容。", "50 memories reached. Manage learned words in Speech settings first.")
      return false
    }
    guard persist(speechMemories + [memory], name: SpeechLearning.fileName) else { return false }
    speechMemories.append(memory)
    lastRememberedMemoryID = memory.id
    ignoreSpeechDifference(difference)
    learningNotice = speechMemoryConflicts.contains(memory.id)
      ? tr("已保存，但与已有纠正冲突，双方暂停提示。请在已学习内容中停用其中一项或调整范围。",
           "Saved with a conflict. Both hints are paused. Disable one or adjust its scope in learned words.")
      : tr("记住了这次用词，下次 Qwen 识别时参考。", "Remembered for the next Qwen recognition.")
    return true
  }

  func ignoreSpeechDifference(_ difference: SpeechDifference) {
    learningIgnored.insert(difference.key)
    learningReview?.differences.removeAll { $0.id == difference.id }
    if learningReview?.differences.isEmpty == true { learningReview = nil }
  }

  @discardableResult func updateSpeechMemory(_ memory: SpeechMemory) -> Bool {
    guard memory.isValid, let index = speechMemories.firstIndex(where: { $0.id == memory.id }) else { return false }
    var next = speechMemories; next[index] = memory
    guard persist(next, name: SpeechLearning.fileName) else { return false }
    speechMemories = next
    return true
  }

  func deleteSpeechMemory(_ id: UUID) {
    let next = speechMemories.filter { $0.id != id }
    guard persist(next, name: SpeechLearning.fileName) else { return }
    speechMemories = next
    stopSpeechObservation(); clearLearningReview()
    if lastRememberedMemoryID == id { lastRememberedMemoryID = nil }
  }

  func undoLastSpeechMemory() {
    if let id = lastRememberedMemoryID { deleteSpeechMemory(id) }
  }

  func clearSpeechMemories() {
    stopSpeechObservation(); clearLearningReview()
    guard persist([SpeechMemory](), name: SpeechLearning.fileName) else { return }
    speechMemories = []; lastRememberedMemoryID = nil
    do { try localStore.discardRecoveryCopies(named: SpeechLearning.fileName) }
    catch { status = tr("学习内容已清空，但恢复副本删除失败，请检查本地存储。", "Memories cleared, but recovery copies could not be removed. Check local storage.") }
    updateStorageNotice()
  }

  private func clearLearningReview() {
    learningTask?.cancel(); learningTask = nil; learningReview = nil; learningNotice = ""
  }

  private func stopSpeechObservation() {
    speechObservationID = nil
    speechObservation?.stop(); speechObservation = nil
  }

  private func makeSpeechObservation(for completed: SavedResult) -> SpeechInputObservation? {
    stopSpeechObservation()
    guard preferences.speechLearningEnabled == true, completed.speechLearningExcluded != true, completed.speechBaseline?.eligible == true,
          completed.origin == "voice" else { return nil }
    let token = UUID()
    var expectedRevision = completed.editRevision ?? 0
    let observation = SpeechInputObservation { [weak self] text in
      guard let self, self.speechObservationID == token, self.preferences.speechLearningEnabled == true,
            self.result?.id == completed.id, self.result?.speechBaseline == completed.speechBaseline,
            (self.result?.editRevision ?? 0) == expectedRevision else { return }
      self.acceptSpeechEdit(text, source: .inputField)
      expectedRevision = self.result?.editRevision ?? 0
    }
    speechObservationID = token; speechObservation = observation
    return observation
  }
  func copyResult() {
    guard let result, !result.output.isEmpty else { return }
    status = delivery.copyText(result.output) ? tr("已复制文字", "Text copied") : tr("复制失败", "Copy failed")
  }
  func insertManually(_ textOverride: String? = nil) {
    guard !busy, let text = textOverride ?? result?.output, !text.isEmpty else { return }
    studioTake = nil
    retryAudio = nil; retryExpiry?.cancel()
    statusHUDTask?.cancel()
    captureFailure = nil
    phase = .selectingTarget
    sessionID = UUID(); target = nil; pendingInsertion = text
    liveTranscript = text
    hudScreenID = nil
    hideWindows?()
    status = tr("请点击目标输入框，再点这里的“确认位置”。", "Click the destination field, then choose Confirm destination here.")
    showHUD?()
    hotkeys.enableEscape(true)
  }
  func confirmInsertion() {
    guard phase == .selectingTarget, let id = sessionID, let text = pendingInsertion else { return }
    guard let target else {
      self.target = delivery.captureTarget()
      status = self.target.map { tr("接收应用：\($0.applicationName)。确认后粘贴。", "Destination: \($0.applicationName). Confirm to paste.") }
        ?? tr("无法确认输入位置。请定位可编辑输入框，或取消后复制文字。", "Cannot confirm the field. Focus an editable field, or cancel and copy the text.")
      return
    }
    phase = .delivering
    status = tr("正在粘贴…", "Pasting…")
    task = Task { [weak self] in
      guard let self, self.sessionID == id, !Task.isCancelled else { return }
      let outcome = await self.delivery.paste(text: text, target: target)
      guard self.sessionID == id else { return }
      self.finish(self.deliveryMessage(outcome), showResult: outcome.isUnavailable, showStatus: true,
                  feedback: outcome.isUnavailable ? .failed : .completed)
    }
  }

  func takeScreenshot() {
    guard activePanelDictation == nil else { return }
    guard !busy else { status = tr("请先结束当前操作。", "Finish the current operation first."); return }
    statusHUDTask?.cancel()
    captureFailure = nil
    phase = .capturing
    studioTake = nil
    retryAudio = nil; retryExpiry?.cancel()
    let id = UUID(); sessionID = id
    hideWorkspaceForCapture?()
    hideWindows?(); hideHUDImmediately?()
    task = Task { [weak self] in
      guard let self else { return }
      guard let url = await self.capture.captureSelection() else {
        guard self.sessionID == id, !Task.isCancelled else { return }
        if let failure = self.capture.failure {
          self.finishCaptureFailure(failure)
        } else {
          self.finish(self.tr("已取消截图", "Screenshot cancelled"), showResult: false)
          self.restoreWorkspaceAfterCapture?()
        }
        return
      }
      guard self.sessionID == id, !Task.isCancelled else { self.capture.delete(url); return }
      self.showingManualInput = false
      self.retryAudio = nil; self.retryExpiry?.cancel()
      self.replaceDraft(SavedResult(original: "", output: "", imageName: url.lastPathComponent, mode: self.preferences.textMode, origin: "screenshot"))
      guard self.persistResult() else { self.finish(self.status, showResult: true); return }
      self.finish(self.tr("圈选或添加文字，按回车完成并复制。", "Mark up the image, then press Return to finish and copy."), showResult: false)
      self.editResultScreenshot()
    }
  }
  func editResultScreenshot() {
    guard !busy, activePanelDictation == nil, isImageOnlyResult, let url = imageURL else { return }
    openScreenshotForEditing?(url)
  }
  func completeScreenshotEditing() {
    guard !busy, isImageOnlyResult else { return }
    status = tr("图片已复制，可直接粘贴。", "Image copied. Ready to paste.")
    hideWindows?()
    hudScreenID = nil
    hudFeedback = .copied
    liveTranscript = ""
    showHUD?()
    dismissFeedback(after: 1.35)
  }
  func finishCaptureFailure(_ failure: CaptureService.Failure) {
    restoreWorkspaceAfterCapture?()
    captureFailure = failure
    let message = failure == .permissionRequired
      ? tr("在系统设置中允许 Tess 录制屏幕后重试。若已开启，请退出并重新打开 Tess。", "Allow Tess to record the screen in System Settings, then retry. If already enabled, quit and reopen Tess.")
      : capture.lastError ?? tr("请重新选择截图区域。", "Try selecting an area again.")
    finish(message, showResult: false, feedback: .failed)
  }
  func openScreenCaptureSettings() {
    hideHUDImmediately?()
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
      NSWorkspace.shared.open(url)
    }
  }
  func removeImage() {
    guard !busy, let url = imageURL else { return }
    if draft?.imageName == url.lastPathComponent { draft?.imageName = nil }
    if recent?.imageName == url.lastPathComponent { recent?.imageName = nil }
    deleteUnreferencedImage(url.lastPathComponent)
    persistResult()
  }
  func newText() {
    guard !busy else { return }
    retryAudio = nil; retryExpiry?.cancel()
    cleanupExpired()
    showingManualInput = true
    openResult?()
  }
  func editManualText(_ text: String) {
    guard !busy, showingManualInput, text != manualText else { return }
    manualText = text
    manualDraft = text.isEmpty ? nil : SavedResult(original: text, output: "", mode: preferences.textMode, origin: "manual-draft")
    persist(manualDraft, name: Self.manualFile)
  }
  func closeManualInput() {
    showingManualInput = false
  }

  func cancel() {
    stopSpeechObservation()
    recordKeyGesture.reset()
    recordingLatched = false
    activeRecordAction = nil
    statusHUDTask?.cancel()
    captureFailure = nil
    guard busy else { hideHUD?(); return }
    let wasCapturing = phase == .capturing
    sessionID = nil; task?.cancel(); task = nil
    stopLiveTranscription()
    liveTranscript = ""
    isPracticing = false
    recorder.cancel(); asr.cancel(); capture.cancel()
    asr.setRecording(false)
    retryAudio = nil; retryExpiry?.cancel(); snapshotKey = nil; target = nil; pendingInsertion = nil
    recordingSnippets = []
    phase = .idle
    status = tr("已取消，已完成的文字仍可恢复。", "Cancelled. Completed text remains available.")
    hudFeedback = .cancelled
    hotkeys.enableEscape(false); persistResult()
    showHUD?()
    dismissFeedback(after: 0.8)
    if wasCapturing { restoreWorkspaceAfterCapture?() }
  }
  func shutdown() { _ = studio.flush(); activePanelDictation?.cancel(); cancel(); retryAudio = nil; retryExpiry?.cancel(); savePreferences(); persistResult(); hotkeys.suspend() }
  func clearTemporaryContent() {
    studioTake = nil
    var workspaceCleared = true
    activePanelDictation?.cancel()
    do { try onClearWorkspaceDrafts?() } catch { workspaceCleared = false }
    do { try localStore.discardRewriteDraft() } catch { workspaceCleared = false }
    cancel()
    clearLearningReview(); learningIgnored.removeAll()
    retryAudio = nil; retryExpiry?.cancel()
    for current in [recent, draft].compactMap({ $0 }) {
      if let name = current.imageName, isCaptureName(name) { pendingCaptureDeletions.insert(name) }
    }
    recent = nil; draft = nil; manualDraft = nil; manualText = ""; showingManualInput = false
    liveTranscript = ""
    hideHUDImmediately?()
    let cleared = persist(manualDraft, name: Self.manualFile)
    let resultsCleared = persistResult()
    for file in ["recent.json", "draft.json", Self.manualFile] {
      do { try localStore.discardRecoveryCopies(named: file) } catch { workspaceCleared = false }
    }
    guard cleared, resultsCleared, workspaceCleared else {
      status = tr("部分暂存内容清除失败，请重试。", "Some temporary content could not be cleared. Please retry.")
      return
    }
    status = tr("已清除暂存结果、截图和草稿。", "Temporary results, screenshots and drafts cleared.")
  }

  private func finish(_ message: String, showResult: Bool, showStatus: Bool = false, feedback: HUDPhase = .completed) {
    recordKeyGesture.reset()
    recordingLatched = false
    activeRecordAction = nil
    statusHUDTask?.cancel()
    stopLiveTranscription()
    let wasPracticing = isPracticing
    if wasPracticing { retryAudio = nil; retryExpiry?.cancel() }
    if retryAudio == nil { recordingSnippets = [] }
    isPracticing = false
    phase = .idle; sessionID = nil; task = nil; snapshotKey = nil; target = nil; pendingInsertion = nil
    asr.setRecording(false)
    status = message; hudFeedback = feedback; hotkeys.enableEscape(false)
    if showResult || wasPracticing { hideHUD?(); openResult?() }
    else if showStatus || feedback == .failed {
      showHUD?()
      dismissFeedback(after: feedback == .failed ? 8 : 2.4)
    } else { hideHUD?() }
  }

  private func dismissFeedback(after seconds: Double) {
    statusHUDTask?.cancel()
    statusHUDTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(seconds))
        while self?.isReadingHUD == true { try await Task.sleep(for: .milliseconds(450)) }
      } catch { return }
      guard let self, !Task.isCancelled, !self.busy else { return }
      self.hideHUD?()
    }
  }

  private func deliveryMessage(_ outcome: DeliveryService.Outcome) -> String {
    switch outcome {
    case .attemptedPaste: tr("已尝试粘贴，请在目标应用确认。", "Paste attempted. Check the destination app.")
    case .copiedToClipboard:
      (delivery.failureDescription(chinese: preferences.language.usesChinese).map { $0 + tr("。", ". ") } ?? "")
        + tr("已复制，回到输入框后按 ⌘V 粘贴。", "Copied. Return to the text field and press ⌘V.")
    case .unavailable(let message): message
    }
  }
  @discardableResult private func persistResult() -> Bool {
    let saved = localStore.writeResults(recent: recent, draft: draft) {
      for name in pendingCaptureDeletions where name != draft?.imageName && name != recent?.imageName {
        capture.delete(capture.capturesDirectory.appendingPathComponent(name))
      }
      pendingCaptureDeletions.removeAll()
    }
    updateStorageNotice()
    if !saved { status = tr("本地保存失败，当前结果仍在面板中。", "Local save failed. The result is still in the panel.") }
    return saved
  }
  private func replaceDraft(_ value: SavedResult?) {
    if let value, value.id != result?.id { stopSpeechObservation(); clearLearningReview(); learningIgnored.removeAll() }
    let oldImage = draft?.imageName
    draft = value
    deleteUnreferencedImage(oldImage)
  }
  private func replaceRecent(_ value: SavedResult?) {
    if let value, value.id != result?.id { stopSpeechObservation(); clearLearningReview(); learningIgnored.removeAll() }
    let oldImage = recent?.imageName
    recent = value
    deleteUnreferencedImage(oldImage)
  }
  private func deleteUnreferencedImage(_ name: String?) {
    guard let name, isCaptureName(name), name != draft?.imageName, name != recent?.imageName else { return }
    pendingCaptureDeletions.insert(name)
  }
  private func cleanupExpired() {
    let cutoff = Date().addingTimeInterval(-LocalStore.temporaryLifetime)
    do { try localStore.discardRewriteDraft(olderThan: cutoff) }
    catch { storageNotice = tr("过期选区改稿清除失败，请在数据与清理中重试。", "An expired rewrite draft could not be cleared. Retry in Data & Cleanup.") }
    guard !busy else { return }
    var changed = false
    if let pending = manualDraft, pending.createdAt < cutoff {
      manualDraft = nil
      manualText = ""
      persist(manualDraft, name: Self.manualFile)
    }
    for isDraft in [false, true] {
      let value = isDraft ? draft : recent
      if let value, value.createdAt < cutoff {
        if value.id == result?.id { stopSpeechObservation(); clearLearningReview() }
        if isDraft { draft = nil } else { recent = nil }
        deleteUnreferencedImage(value.imageName)
        changed = true
      }
    }
    if let files = try? FileManager.default.contentsOfDirectory(at: capture.capturesDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
      for file in files where isCaptureName(file.lastPathComponent) {
        if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified < cutoff {
          if draft?.imageName == file.lastPathComponent { draft?.imageName = nil; changed = true }
          if recent?.imageName == file.lastPathComponent { recent?.imageName = nil; changed = true }
          pendingCaptureDeletions.insert(file.lastPathComponent)
          changed = true
        }
      }
    }
    if changed { persistResult() }
  }
  private func isCaptureName(_ name: String) -> Bool {
    name.hasSuffix(".png") && UUID(uuidString: String(name.dropLast(4))) != nil
  }
  @discardableResult private func persist<T: Encodable>(_ value: T, name: String) -> Bool {
    do {
      try localStore.write(value, name: name)
      updateStorageNotice()
      return true
    } catch {
      updateStorageNotice()
      status = tr("本地保存失败，当前结果仍在面板中。", "Local save failed. The result is still in the panel.")
      return false
    }
  }
  func retryLocalSave() {
    configurations.retryLocalSave()
    savePreferences()
    persistResult()
  }
  func revealStorageRecovery() {
    guard storageRecoveryAvailable else { return }
    NSWorkspace.shared.open(localStore.recoveryDirectory)
  }
  private func updateStorageNotice() {
    if librarySaveFailed {
      storageNotice = tr("片段或项目词库未保存，仍沿用原内容。请检查可用空间，再回到原处保存更改。",
                         "Snippet or project changes could not be saved. Check free space and save again in the editor. Previous content is unchanged.")
    } else if !localStore.failedWrites.isEmpty || configurations.hasSaveFailure {
      storageNotice = tr("本地保存失败，当前内容仍在面板中。请先复制重要文字，检查可用空间后重试保存。",
                         "Local save failed. Your current content remains in the panel. Copy important text, check free space, then retry saving.")
    } else if !localStore.unreadableNames.isEmpty || configurations.hasUnreadableFiles {
      storageNotice = tr("部分本地内容无法读取，原文件尚未改动。重试保存前会先保留恢复副本。",
                         "Some local content could not be read. Original files are unchanged; retrying will preserve recovery copies before saving.")
    } else if storageRecoveryAvailable {
      storageNotice = tr("已保留本地恢复文件，请查看后处理。文件中的内容不会自动加入最近结果。",
                         "Local recovery files are preserved for your review. Their content is not automatically added to recent results.")
    } else { storageNotice = nil }
  }
}

extension DeliveryService.Outcome {
  var isUnavailable: Bool { if case .unavailable = self { return true }; return false }
  var isCopied: Bool { if case .copiedToClipboard = self { return true }; return false }
}
