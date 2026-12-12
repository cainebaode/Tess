import AppKit
import Foundation

// Only external effects are replaced. The executable compiles production AppModel.swift.
@MainActor final class ASRService {
    var selectedModel: ASRModel = .qwenSmall
    var transcripts: [Result<String, Error>] = [.success("隔离语音结果")]
    var partials = ["第一段转录", "第一段修正后的转录"]
    var holdPartial = false
    private(set) var partialCalls = 0
    private(set) var contexts: [String?] = []
    private(set) var pendingPartial: CheckedContinuation<String, Never>?
    init(modelsDirectory: URL) {}
    func isReady(_ model: ASRModel) -> Bool { true }
    func prepare(model: ASRModel?) async throws {}
    func setRecording(_ value: Bool) {}
    func cancel() {}
    func cancelPartialTranscription() {}
    func transcribePartial(_ audio: RecordedAudio, sessionID: UUID, language: String?, model: ASRModel?, context: String?) async throws -> String {
        precondition(audio.sessionID == sessionID)
        partialCalls += 1
        contexts.append(context)
        if holdPartial { return await withCheckedContinuation { pendingPartial = $0 } }
        return partials.count > 1 ? partials.removeFirst() : partials[0]
    }
    func completeHeldPartial(_ text: String) {
        let continuation = pendingPartial; pendingPartial = nil; continuation?.resume(returning: text)
    }
    func transcribe(_ audio: RecordedAudio, sessionID: UUID, language: String?, model: ASRModel?, context: String? = nil) async throws -> String {
        precondition(audio.sessionID == sessionID, "Retry audio must receive its new session ID")
        contexts.append(context)
        return try transcripts.removeFirst().get()
    }
}
enum ASRError: Error { case silence, isolatedFailure, busy, modelNotReady }

@MainActor final class AudioRecorder {
    var selectedDeviceID: UInt32?
    var elapsed: TimeInterval = 0
    var level: Float = 0
    var levelHistory = [Float](repeating: 0, count: 32)
    var isQuiet = false
    var hasSpeech = true
    var onLimit: (() -> Void)?
    var onWarning: (() -> Void)?
    var onError: ((Error) -> Void)?
    private(set) var startCount = 0
    private var sessionID: UUID?
    var previewSamples = 0
    func start(sessionID: UUID) async throws { self.sessionID = sessionID; startCount += 1; previewSamples = 0 }
    func stop() -> RecordedAudio? {
        sessionID.map { RecordedAudio(sessionID: $0, samples: [0.1], sampleRate: 16_000, hasSpeech: hasSpeech) }
    }
    func cancel() { sessionID = nil; elapsed = 0 }
    func cancel(sessionID: UUID) { if self.sessionID == sessionID { cancel() } }
    func snapshot(sessionID: UUID, startingAt: Int? = nil) -> RecordedAudio? {
        guard self.sessionID == sessionID else { return nil }
        previewSamples += 8_000
        let count = min(12 * 16_000, max(0, previewSamples - (startingAt ?? 0)))
        return RecordedAudio(sessionID: sessionID, samples: Array(repeating: 0.1, count: count), sampleRate: 16_000, hasSpeech: true)
    }
}

@MainActor final class HotkeyService {
    var lastError: String?
    var onPress: ((ShortcutAction, TimeInterval) -> Void)?
    var onRelease: ((ShortcutAction, TimeInterval) -> Void)?
    var onCancel: (() -> Void)?
    var onRecordInterrupt: ((ShortcutAction) -> Void)?
    private(set) var registerCount = 0
    private(set) var refreshCount = 0
    private(set) var interruptCount = 0
    private(set) var suspended = false
    func register(_ bindings: [ShortcutAction: ShortcutBinding]) { registerCount += 1; suspended = false }
    func set(_ action: ShortcutAction, binding: ShortcutBinding?) -> Bool { true }
    func enableEscape(_ enabled: Bool) {}
    func refreshFn() { refreshCount += 1 }
    func interruptForSessionChange() { interruptCount += 1 }
    func suspend() { suspended = true }
}

@MainActor final class DeliveryService {
    struct RewriteSelection { let pid: pid_t; let appName: String; let original: String; let writable: Bool }
    enum RewriteCapture { case selection(RewriteSelection), manual(String), secure }
    struct RewriteUndo { let original: String; let inserted: String }
    enum RewriteOutcome { case replaced(RewriteUndo), unconfirmed, unavailable }
    enum UndoOutcome { case restored, unconfirmed, unavailable }
    var testDocument = "请在 12 月 18 日付款 3,800 元。\n完成后请回信。"
    func captureRewriteSelection() -> RewriteCapture {
        .selection(.init(pid: 123, appName: "隔离编辑器", original: testDocument, writable: true))
    }
    func replaceRewriteSelection(_ target: RewriteSelection, with replacement: String) async -> RewriteOutcome {
        guard testDocument.utf16.elementsEqual(target.original.utf16) else { return .unavailable }
        testDocument = replacement
        return .replaced(.init(original: target.original, inserted: replacement))
    }
    func undoRewriteSelection(_ receipt: RewriteUndo) async -> UndoOutcome {
        guard testDocument.utf16.elementsEqual(receipt.inserted.utf16) else { return .unavailable }
        testDocument = receipt.original
        return .restored
    }
    final class Target {
        var applicationName = "Isolated editor"
        var applicationID: String? = "test.editor"
        var screenID: CGDirectDisplayID? = nil
        private(set) var stopTrackingCount = 0
        func stopTracking() { stopTrackingCount += 1 }
    }
    enum Outcome { case attemptedPaste, copiedToClipboard, unavailable(String) }
    var onCapture: (() -> Void)?
    var holdDelivery = false
    private(set) var capturedTargets: [Target] = []
    private(set) var pendingDelivery: CheckedContinuation<Void, Never>?
    private(set) var completedDeliveries = 0
    private(set) var delivered: [String] = []
    init(diagnosticURL: URL? = nil) {}
    func startDesktopAccessibilityPreparation() {}
    func failureDescription(chinese: Bool) -> String? { nil }
    func captureTarget(compatibilityShortcut: (keyCode: UInt32, modifiers: UInt32)? = nil) -> Target? {
        onCapture?()
        let target = Target()
        capturedTargets.append(target)
        return target
    }
    func deliverVoice(text: String, target: Target?, observation: SpeechInputObservation? = nil) async -> Outcome {
        precondition(target != nil, "Ordinary voice delivery must retain a target")
        delivered.append(text)
        if holdDelivery { await withCheckedContinuation { pendingDelivery = $0 } }
        completedDeliveries += 1
        return .attemptedPaste
    }
    func completeHeldDelivery() {
        let continuation = pendingDelivery; pendingDelivery = nil; continuation?.resume()
    }
    func paste(text: String, target: Target?) async -> Outcome { .attemptedPaste }
    func copyText(_ text: String) -> Bool { true }
}

@MainActor final class CaptureService {
    enum Failure { case permissionRequired, captureFailed }
    private(set) var lastError: String?
    private(set) var failure: Failure?
    let capturesDirectory: URL
    var nextFailure: Failure?
    var nextURL: URL?
    var holdResponse = false
    private(set) var calls = 0
    private(set) var pending: CheckedContinuation<URL?, Never>?
    private(set) var deleted: [URL] = []
    init(capturesDirectory: URL) { self.capturesDirectory = capturesDirectory }
    func captureSelection() async -> URL? {
        calls += 1
        failure = nextFailure
        lastError = nextFailure == nil ? nil : "Isolated capture failure"
        if holdResponse { return await withCheckedContinuation { pending = $0 } }
        return nextURL
    }
    // Deliberately allow a late OS completion after cancellation.
    func cancel() {}
    func completeHeld(with url: URL?) { let wait = pending; pending = nil; wait?.resume(returning: url) }
    func delete(_ url: URL) {
        precondition(url.deletingLastPathComponent() == capturesDirectory)
        deleted.append(url)
        try? FileManager.default.removeItem(at: url)
    }
}

@MainActor private final class Scenario {
    let app: AppModel
    let old: SavedResult
    let oldImage: URL
    var events: [String] = []
    var openedResults: Int { events.filter { $0 == "result" }.count }
    var openedScreenshots: [URL] = []

    init(root: URL) throws {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let captures = directory.appendingPathComponent("Captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        oldImage = captures.appendingPathComponent(UUID().uuidString + ".png")
        try Data("isolated image fixture".utf8).write(to: oldImage)
        old = SavedResult(original: "隔离旧内容", output: "隔离旧内容", imageName: oldImage.lastPathComponent, mode: .raw, origin: "screenshot")
        for name in ["recent.json", "draft.json"] { try JSONEncoder().encode(old).write(to: directory.appendingPathComponent(name)) }
        setenv("TESS_DATA_DIRECTORY", directory.path, 1)
        app = AppModel()
        app.preferences.completedOnboarding = true
        app.preferences.language = .chinese
        app.preferences.textMode = .raw
        app.preferences.alwaysPreview = false
        app.delivery.onCapture = { [weak self] in self?.events.append("target") }
        app.hideWindows = { [weak self] in self?.events.append("hideWindows") }
        app.showHUD = { [weak self] in self?.events.append("showHUD") }
        app.hideHUD = { [weak self] in self?.events.append("hideHUD") }
        app.hideHUDImmediately = { [weak self] in self?.events.append("hideHUDImmediately") }
        app.openResult = { [weak self] in self?.events.append("result") }
        app.openScreenshotForEditing = { [weak self] url in self?.openedScreenshots.append(url) }
        app.openSettings = { preconditionFailure("No interaction case should need real settings") }
    }

    func newImage() throws -> URL {
        let url = app.capture.capturesDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data("isolated new image".utf8).write(to: url)
        return url
    }

    func assertOldContentIntact() throws {
        precondition(app.result?.id == old.id && app.result?.output == old.output)
        precondition(!app.isImageOnlyResult, "An existing image with text must keep its text result view")
        precondition(FileManager.default.fileExists(atPath: oldImage.path))
        let saved = try JSONDecoder().decode(SavedResult.self, from: Data(contentsOf: app.directory.appendingPathComponent("draft.json")))
        precondition(saved.id == old.id && saved.imageName == old.imageName)
    }
}

@main @MainActor struct InteractionCheck {
    private static func checkUpgradeAndSelectionRewrite(root: URL) async throws {
        guard let endpoint = ProcessInfo.processInfo.environment["TESS_TEST_TEXT_URL"] else { return }
        let directory = root.appendingPathComponent("v2-preferences", isDirectory: true)
        setenv("TESS_DATA_DIRECTORY", directory.path, 1)
        let store = LocalStore(directory: directory)
        var previous = AppPreferences()
        previous.shortcutVersion = 3
        previous.promptCatalogVersion = 1
        previous.bindings[.rewriteSelection] = nil
        previous.bindings[.custom2] = nil
        previous.completedOnboarding = true
        previous.onboardingStep = 4
        previous.onboardingPracticePassed = true
        previous.asrModel = .qwenSmall
        previous.microphoneID = 789
        previous.language = .chinese
        previous.speechLearningEnabled = true
        let originalBindings = previous.bindings
        try store.write(previous, name: "preferences.json")
        let legacy = SavedResult(original: "既有听写", output: "既有听写", mode: .raw, origin: "voice")
        try store.write(legacy, name: "draft.json")
        let settings = APIConfigurationStore(storageDirectory: directory)
        var config = APIPreset.all.first { $0.id == "ollama" }!.configuration()
        config.modelID = "rewrite-check"
        config.baseURL = endpoint
        precondition(settings.save(config))
        precondition(settings.setCurrent(settings.configurations[0].id))
        let app = AppModel()
        var migrated = app.preferences.bindings
        precondition(migrated.removeValue(forKey: .rewriteSelection) == ShortcutAction.rewriteSelection.defaults)
        precondition(migrated == originalBindings && app.preferences.bindings[.record] == .fn)
        precondition(app.preferences.completedOnboarding && app.preferences.onboardingPracticePassed == true && app.preferences.onboardingStep == 4)
        precondition(app.preferences.microphoneID == 789 && app.preferences.asrModel == .qwenSmall && app.preferences.speechLearningEnabled == true)
        precondition(app.result?.id == legacy.id && app.configurations.current?.modelID == config.modelID)
        var active: SelectionRewriteSession?
        app.openSelectionRewrite = {
            active = SelectionRewriteSession(app: app)
            active?.startVoice()
        }
        app.asr.transcripts = [.success("压成三句，保留日期和金额")]
        app.hotkeys.onPress?(.rewriteSelection, 1)
        guard let session = active else { preconditionFailure("Shortcut must reach the selection rewrite session") }
        try await waitFor("panel recording started") { session.voice.phase == .recording }
        app.hotkeys.onPress?(.record, 2)
        app.hotkeys.onRelease?(.record, 2.3)
        precondition(!app.isRecording && app.recorder.startCount == 0)
        session.voice.stop()
        try await waitFor("rewrite service returned") { !session.parts.isEmpty }
        let original = app.delivery.testDocument
        precondition(session.instruction == "压成三句，保留日期和金额" && session.accepted == "12 月 18 日付款 3,800 元。\n请回信。")
        precondition(app.delivery.testDocument == original && app.result?.id == legacy.id)
        precondition(app.activePanelDictation == nil)
        await session.applyOrUndo()
        precondition(session.didReplace && session.canUndo && app.delivery.testDocument == session.accepted)
        await session.applyOrUndo()
        precondition(!session.canUndo && app.delivery.testDocument == original)
        let expectedRevision = session.accepted
        session.close()
        app.shutdown()
        let reopened = AppModel()
        let previousRewrite = SelectionRewriteSession(app: reopened)
        previousRewrite.restore()
        precondition(previousRewrite.original == original && previousRewrite.accepted == expectedRevision && !previousRewrite.writable)
        precondition(reopened.result?.id == legacy.id && reopened.preferences.bindings == app.preferences.bindings && reopened.speechMemories.isEmpty)
        let name = LocalStore.selectionRewriteFile
        let file = directory.appendingPathComponent(name)
        let data = try Data(contentsOf: file)
        let oldRecovery = try store.recoveryCopy("原文恢复副本", name: name)
        let preferencesRecovery = try store.recoveryCopy("设置恢复副本", name: "preferences.json")
        let expired = Date.now.addingTimeInterval(-LocalStore.temporaryLifetime - 2)
        for url in [file, oldRecovery] {
            try FileManager.default.setAttributes([.modificationDate: expired], ofItemAtPath: url.path)
        }
        let heldWindow = SelectionRewriteSession(app: reopened)
        precondition(!heldWindow.hasSavedDraft, "A stale file cannot be restored before the cleanup timer runs")
        reopened.showResult()
        precondition(!FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: oldRecovery.path))
        heldWindow.restore()
        precondition(!heldWindow.hasSavedDraft && heldWindow.parts.isEmpty)
        try data.write(to: file)
        let recovery = try store.recoveryCopy("原文恢复副本", name: name)
        let originalsRecovery = try store.recoveryCopy("旧草稿恢复副本", name: "draft.json")
        let clearedWindow = SelectionRewriteSession(app: reopened)
        clearedWindow.restore()
        precondition(clearedWindow.hasSavedDraft)
        clearedWindow.instruction = "不得迟到写回"
        clearedWindow.generate()
        var workspaceClears = 0
        reopened.onClearWorkspaceDrafts = { workspaceClears += 1; clearedWindow.close(); heldWindow.close(); previousRewrite.close() }
        reopened.clearTemporaryContent()
        try await Task.sleep(for: .milliseconds(75))
        precondition(workspaceClears == 1 && clearedWindow.original.isEmpty && clearedWindow.parts.isEmpty && !clearedWindow.hasSavedDraft)
        precondition(!FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: recovery.path))
        precondition(!FileManager.default.fileExists(atPath: originalsRecovery.path) && FileManager.default.fileExists(atPath: preferencesRecovery.path))
        reopened.shutdown()
        let afterClear = AppModel()
        let empty = SelectionRewriteSession(app: afterClear)
        precondition(!empty.hasSavedDraft && afterClear.result == nil && afterClear.preferences.completedOnboarding)
        precondition(afterClear.configurations.current?.modelID == config.modelID && afterClear.preferences.speechLearningEnabled == true)
        empty.close()
        afterClear.shutdown()
        print("24h expiry, explicit clear, pending rewrite cancellation and recovery-file isolation passed.")
        print("V2 upgrade plus live AppModel, PanelDictation and selection rewrite workflow passed with loopback text service and isolated devices.")
    }

    private static func checkPromptPreferences(root: URL) async throws {
        var previous = AppPreferences()
        previous.language = .english
        previous.holdToRecord = false
        previous.alwaysPreview = true
        previous.textMode = .polish
        previous.recognitionLanguage = "en"
        previous.shortcutVersion = 2
        previous.completedOnboarding = true
        previous.onboardingStep = 4
        previous.onboardingPracticePassed = true
        previous.asrModel = .qwenSmall
        previous.microphoneID = 123
        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(previous)) as! [String: Any]
        legacyJSON.removeValue(forKey: "textPrompts")
        let restored = try JSONDecoder().decode(AppPreferences.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        precondition(restored.textPrompts == nil, "Older preferences must use the default prompts")
        precondition(restored.language == previous.language && restored.holdToRecord == previous.holdToRecord && restored.alwaysPreview == previous.alwaysPreview)
        precondition(restored.textMode == previous.textMode && restored.recognitionLanguage == previous.recognitionLanguage && restored.bindings == previous.bindings)
        precondition(restored.shortcutVersion == previous.shortcutVersion && restored.completedOnboarding == previous.completedOnboarding)
        precondition(restored.onboardingStep == previous.onboardingStep && restored.onboardingPracticePassed == previous.onboardingPracticePassed)
        precondition(restored.asrModel == previous.asrModel && restored.microphoneID == previous.microphoneID)

        let scenario = try Scenario(root: root)
        var prompts = TextPrompt.defaults
        let custom = TextPrompt(name: "我的英文摘要", instructions: "提炼为三条英文要点。")
        prompts.append(custom)
        precondition(scenario.app.savePromptLibrary(prompts))
        precondition(scenario.app.setPrompt(custom.id, for: .custom1))
        precondition(scenario.app.setPrompt(custom.id, for: .custom2), "Both shortcuts may share a prompt")
        precondition(!scenario.app.savePromptLibrary(prompts.filter { $0.id != custom.id }), "Bound prompts cannot be removed")
        precondition(!scenario.app.savePromptLibrary(prompts + [custom]), "Prompt IDs must be unique")
        precondition(!scenario.app.savePromptLibrary(prompts + [TextPrompt(name: "", instructions: "内容")]))
        precondition(!scenario.app.savePromptLibrary(prompts + [TextPrompt(name: "名称", instructions: " \n")]))
        precondition(!scenario.app.setShortcut(.record, binding: nil), "Fn cannot be removed")
        precondition(!scenario.app.setShortcut(.custom1, binding: .fn), "Fn stays reserved for plain dictation")
        let preferencesFile = scenario.app.directory.appendingPathComponent("preferences.json")
        let persisted = try JSONDecoder().decode(AppPreferences.self, from: Data(contentsOf: preferencesFile))
        precondition(persisted.availablePrompts == prompts && persisted.prompt(for: .custom1) == custom && persisted.prompt(for: .custom2) == custom)
        let reopened = AppModel()
        precondition(reopened.preferences.availablePrompts == prompts && reopened.preferences.prompt(for: .custom2) == custom)
        precondition(reopened.preferences.completedOnboarding && reopened.preferences.language == .chinese)

        scenario.app.preferences.textMode = .custom1
        scenario.app.hotkeys.onPress?(.record, 1)
        try await waitFor("Fn plain dictation") { scenario.app.isRecording }
        precondition(scenario.app.activeMode == .raw && !scenario.app.hudSnapshot.includesEditing,
                     "Fn must ignore the selected processing prompt and work without a text service")
        precondition(scenario.app.hudSnapshot.subtitle.contains("松开"))
        scenario.app.hotkeys.onRelease?(.record, 1.1)
        precondition(scenario.app.isRecording && scenario.app.hudSnapshot.subtitle.contains("再按一次"))
        scenario.app.cancel()
        scenario.app.isReadingHUD = true
        try await Task.sleep(for: .seconds(1))
        precondition(scenario.events.last == "showHUD", "Hover should keep feedback visible")
        scenario.app.isReadingHUD = false
        try await waitFor("dismiss after leaving the HUD") { scenario.events.last == "hideHUD" }

        var configuration = APIPreset.all.first { $0.id == "ollama" }!.configuration()
        configuration.modelID = "isolated-no-network"
        precondition(scenario.app.configurations.save(configuration))
        let saved = scenario.app.configurations.configurations[0]
        precondition(scenario.app.configurations.markTested(saved, result: TextResult(original: "样例", output: "结果", modelID: configuration.modelID)))
        precondition(scenario.app.configurations.setCurrent(saved.id))
        for (index, action) in [ShortcutAction.custom1, .custom2].enumerated() {
            scenario.app.hotkeys.onPress?(action, Double(index + 2))
            try await waitFor("custom shortcut recording") { scenario.app.isRecording }
            precondition(scenario.app.activeMode == action.recordMode && scenario.app.hudSnapshot.mode == custom.name)
            prompts[prompts.count - 1].name = "下次生效的名称"
            precondition(scenario.app.savePromptLibrary(prompts))
            precondition(scenario.app.setPrompt("digest", for: action.recordMode!))
            precondition(scenario.app.hudSnapshot.mode == custom.name, "An active session must retain its prompt snapshot")
            scenario.app.cancel()
            precondition(scenario.app.setPrompt(custom.id, for: action.recordMode!))
            prompts[prompts.count - 1] = custom
            precondition(scenario.app.savePromptLibrary(prompts))
        }
        try FileManager.default.removeItem(at: preferencesFile)
        try FileManager.default.createDirectory(at: preferencesFile, withIntermediateDirectories: true)
        precondition(!scenario.app.savePromptLibrary(TextPrompt.defaults + [custom]), "A failed write must be reported")
        precondition(!scenario.app.setPrompt("rewrite", for: .custom1))
        precondition(scenario.app.preferences.availablePrompts == prompts && scenario.app.preferences.prompt(for: .custom1) == custom,
                     "A failed save must keep the active library and binding")
    }

    static func waitFor(_ description: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Timed out: " + description)
    }

    private static func record(_ scenario: Scenario, attaching: Bool = false) async throws {
        scenario.app.startRecording(mode: .raw, attachingToScreenshot: attaching)
        try await waitFor("recording") { scenario.app.isRecording }
        scenario.app.stopRecording()
        try await waitFor("voice finished") { !scenario.app.busy }
    }

    private static func checkIndependentDraft(root: URL) async throws {
        let scenario = try Scenario(root: root)
        let app = scenario.app
        app.newText()
        app.editManualText("留到稍后再写")
        app.closeManualInput()
        try scenario.assertOldContentIntact()
        app.preferences.contextCorrectionModes = [.raw]
        app.startRecording(localPreview: true)
        try await waitFor("local-only preview") { app.isRecording }
        precondition(!app.hudSnapshot.includesEditing && !scenario.events.contains("target"))
        app.stopRecording()
        try await waitFor("preview did not paste") { !app.busy }
        precondition(app.delivery.delivered.isEmpty && app.result?.output == "隔离语音结果")
        precondition(!app.preferences.alwaysPreview && app.preferences.correctsContext(for: .raw))
        app.editOutput("修改听写")
        app.insertManually("仅插入原文")
        precondition(app.hudSnapshot.transcript == "仅插入原文" && app.result?.output == "修改听写")
        app.cancel()
        app.shutdown()
        let restored = AppModel()
        restored.newText()
        precondition(restored.showingManualInput && restored.manualText == "留到稍后再写")
        restored.showResult()
        precondition(!restored.showingManualInput && restored.result?.output == "修改听写")
        restored.clearTemporaryContent()
        restored.shutdown()
        let afterClear = AppModel()
        precondition(afterClear.manualText.isEmpty && afterClear.result == nil)
        afterClear.shutdown()

        let legacy = SavedResult(original: "迁移旧草稿", output: "迁移旧草稿", mode: .raw, origin: "manual-draft")
        try JSONEncoder().encode(legacy).write(to: app.directory.appendingPathComponent("draft.json"))
        let migrated = AppModel()
        precondition(migrated.manualText == legacy.original && migrated.result == nil)
        migrated.shutdown()
        var expired = legacy
        expired.createdAt = .distantPast
        try JSONEncoder().encode(expired).write(to: app.directory.appendingPathComponent("manual-draft.json"))
        let cleaned = AppModel()
        precondition(cleaned.manualText.isEmpty)
        cleaned.shutdown()
        print("V2 local-only preview, independent draft, migration, expiry, cleanup and insertion override passed.")
    }

    static func main() async throws {
        let priorDirectory = ProcessInfo.processInfo.environment["TESS_DATA_DIRECTORY"]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Tess-interaction-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            if let priorDirectory { setenv("TESS_DATA_DIRECTORY", priorDirectory, 1) } else { unsetenv("TESS_DATA_DIRECTORY") }
            try? FileManager.default.removeItem(at: root)
        }
        try await checkUpgradeAndSelectionRewrite(root: root)
        try await checkIndependentDraft(root: root)
        try await checkPromptPreferences(root: root)
        try await checkSpeechOptimizations(root: root)
        try await checkVoiceSnippets(root: root)
        try await checkVocabularyProjects(root: root)
        try await checkStudio(root: root)
        try await SpeechLearningCheck.run(root: root)

        // Local notifications exercise production observer routing without sleeping the Mac.
        let interrupted = try Scenario(root: root)
        let center = NSWorkspace.shared.notificationCenter
        for (stop, resume) in [(NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                               (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            interrupted.app.startRecording(mode: .raw)
            try await waitFor("recording before system interruption") { interrupted.app.isRecording }
            let interruptions = interrupted.app.hotkeys.interruptCount
            center.post(name: stop, object: nil)
            try await waitFor("system interruption cancelled recording") {
                !interrupted.app.busy && interrupted.app.hotkeys.interruptCount == interruptions + 1
            }
            precondition(interrupted.app.delivery.delivered.isEmpty)
            precondition(!interrupted.app.hotkeys.suspended)
            let refreshes = interrupted.app.hotkeys.refreshCount
            center.post(name: resume, object: nil)
            try await waitFor("Fn refreshed after system interruption") { interrupted.app.hotkeys.refreshCount == refreshes + 1 }
            precondition(interrupted.app.hotkeys.registerCount == 1, "Recovery must not replace current shortcut registrations")
        }
        // Shortcut recording deliberately suspends hotkeys; sleep/wake must preserve that state.
        interrupted.app.hotkeys.suspend()
        let interruptions = interrupted.app.hotkeys.interruptCount
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitFor("interrupted while shortcuts suspended") { interrupted.app.hotkeys.interruptCount == interruptions + 1 }
        let refreshes = interrupted.app.hotkeys.refreshCount
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitFor("wake while shortcuts suspended") { interrupted.app.hotkeys.refreshCount == refreshes + 1 }
        precondition(interrupted.app.hotkeys.suspended && interrupted.app.hotkeys.registerCount == 1)
        interrupted.app.shutdown()

        // Retained targets prove cancel stops tracking before an in-flight delivery returns.
        let tracking = try Scenario(root: root)
        tracking.app.asr.transcripts = [.success("取消前的结果"), .success("重新录音的结果")]
        tracking.app.delivery.holdDelivery = true
        tracking.app.startRecording(mode: .raw)
        try await waitFor("recording before held delivery") { tracking.app.isRecording }
        let cancelledTarget = tracking.app.delivery.capturedTargets[0]
        tracking.app.stopRecording()
        try await waitFor("held target delivery") { tracking.app.delivery.pendingDelivery != nil }
        precondition(cancelledTarget.stopTrackingCount == 0)
        tracking.app.cancel()
        precondition(cancelledTarget.stopTrackingCount == 1 && !tracking.app.busy,
                     "Cancel must synchronously stop tracking even while delivery retains its target")
        precondition(tracking.app.delivery.pendingDelivery != nil)
        tracking.app.delivery.holdDelivery = false
        tracking.app.startRecording(mode: .raw)
        precondition(tracking.app.delivery.capturedTargets.count == 2)
        let nextTarget = tracking.app.delivery.capturedTargets[1]
        precondition(cancelledTarget.stopTrackingCount == 1 && nextTarget.stopTrackingCount == 0)
        try await waitFor("recording after cancelled delivery") { tracking.app.isRecording }
        tracking.app.delivery.completeHeldDelivery()
        try await waitFor("cancelled delivery returned") { tracking.app.delivery.completedDeliveries == 1 }
        precondition(tracking.app.isRecording && nextTarget.stopTrackingCount == 0,
                     "A late delivery must not stop the new target")
        tracking.app.stopRecording()
        try await waitFor("reentered recording finished") { !tracking.app.busy }
        precondition(tracking.app.delivery.capturedTargets.allSatisfy { $0.stopTrackingCount == 1 },
                     "Finish must stop its target without stopping an old target again")
        tracking.app.startRecording(mode: .raw)
        precondition(tracking.app.delivery.capturedTargets.count == 3)
        precondition(tracking.app.delivery.capturedTargets[2].stopTrackingCount == 0)
        tracking.app.cancel()
        precondition(tracking.app.delivery.capturedTargets.allSatisfy { $0.stopTrackingCount == 1 },
                     "Immediate cancellation after recapture must leave no target tracking")
        tracking.app.shutdown()

        // Setup must not succeed from a click, cancellation, silence or a failed recognizer.
        let setup = try Scenario(root: root)
        setup.app.preferences.completedOnboarding = false
        setup.app.preferences.onboardingStep = 0
        setup.app.startRecording()
        precondition(!setup.app.busy && setup.app.recorder.startCount == 0)
        setup.app.preferences.onboardingStep = 3
        setup.app.startRecording()
        try await waitFor("practice recording") { setup.app.isRecording }
        setup.app.cancel()
        precondition(setup.app.preferences.onboardingPracticePassed != true)
        precondition(setup.app.delivery.delivered.isEmpty)
        setup.app.recorder.hasSpeech = false
        try await record(setup)
        precondition(setup.app.preferences.onboardingPracticePassed != true)
        setup.app.recorder.hasSpeech = true
        setup.app.asr.transcripts = [.failure(ASRError.isolatedFailure), .success("真实管线替身结果")]
        try await record(setup)
        precondition(setup.app.preferences.onboardingPracticePassed != true)
        try await record(setup)
        precondition(setup.app.preferences.onboardingPracticePassed == true)
        precondition(setup.app.practiceTranscript == "真实管线替身结果")
        precondition(setup.app.delivery.delivered.isEmpty && !setup.events.contains("hideWindows"))
        precondition(!setup.app.preferences.completedOnboarding, "Practice alone must not complete external-input setup")
        let savedSetup = try JSONDecoder().decode(AppPreferences.self, from: Data(contentsOf: setup.app.directory.appendingPathComponent("preferences.json")))
        precondition(savedSetup.onboardingStep == 3 && savedSetup.onboardingPracticePassed == true)
        setup.app.preferences.onboardingStep = 4
        setup.app.asr.transcripts = [.success("外部输入")]
        try await record(setup)
        precondition(setup.app.delivery.delivered == ["外部输入"])
        setup.app.shutdown()

        // Preview replaces revisions, remains separate from delivery, and final text wins.
        let live = try Scenario(root: root)
        live.app.startRecording(mode: .raw)
        try await waitFor("first live preview") { live.app.liveTranscript == "第一段转录" }
        precondition(live.app.isRecording && live.app.delivery.delivered.isEmpty)
        precondition(live.app.hudSnapshot.transcript == "第一段转录")
        try await waitFor("revised live preview") { live.app.liveTranscript == "第一段修正后的转录" }
        live.app.stopRecording()
        try await waitFor("final live result") { !live.app.busy }
        precondition(live.app.liveTranscript == "隔离语音结果")
        precondition(live.app.delivery.delivered == ["隔离语音结果"])
        live.app.manualText = "新的手动文字"
        live.app.processManual()
        precondition(live.app.hudSnapshot.transcript == "新的手动文字")
        try await waitFor("manual result after voice") { !live.app.busy }
        live.app.editOutput("编辑后的待插入文字")
        live.app.insertManually()
        live.app.confirmInsertion()
        live.app.confirmInsertion()
        precondition(live.app.hudSnapshot.transcript == "编辑后的待插入文字")
        try await waitFor("manual insertion after voice") { !live.app.busy }
        live.app.shutdown()

        // An uncooperative preview response cannot overwrite a new recording.
        let latePreview = try Scenario(root: root)
        latePreview.app.asr.holdPartial = true
        latePreview.app.startRecording(mode: .raw)
        try await waitFor("held live preview") { latePreview.app.asr.pendingPartial != nil }
        latePreview.app.cancel()
        precondition(latePreview.app.liveTranscript.isEmpty && latePreview.app.delivery.delivered.isEmpty)
        latePreview.app.asr.holdPartial = false
        latePreview.app.startRecording(mode: .raw)
        try await waitFor("new live preview") { latePreview.app.liveTranscript == "第一段转录" }
        latePreview.app.asr.completeHeldPartial("已取消会话的迟到文字")
        await Task.yield()
        precondition(latePreview.app.liveTranscript == "第一段转录" && latePreview.app.isRecording)
        latePreview.app.shutdown()

        // Stopping with a preview in flight must never deliver that preview as final text.
        let stoppingPreview = try Scenario(root: root)
        stoppingPreview.app.asr.holdPartial = true
        stoppingPreview.app.startRecording(mode: .raw)
        try await waitFor("preview before stop") { stoppingPreview.app.asr.pendingPartial != nil }
        stoppingPreview.app.stopRecording()
        try await waitFor("final result before stale preview") { !stoppingPreview.app.busy }
        stoppingPreview.app.asr.completeHeldPartial("未完成的旧片段")
        await Task.yield()
        precondition(stoppingPreview.app.liveTranscript == "隔离语音结果")
        precondition(stoppingPreview.app.delivery.delivered == ["隔离语音结果"])
        stoppingPreview.app.shutdown()

        // Existing windows close only after target capture; an old image does not attach implicitly.
        for preview in [false, true] {
            let scenario = try Scenario(root: root)
            scenario.app.preferences.alwaysPreview = preview
            try await record(scenario)
            precondition(Array(scenario.events.prefix(3)) == ["target", "hideWindows", "showHUD"])
            precondition(scenario.app.result?.imageName == nil && scenario.app.result?.origin == "voice")
            precondition(scenario.openedResults == (preview ? 1 : 0))
            precondition(scenario.app.delivery.delivered.count == (preview ? 0 : 1))
            scenario.app.shutdown()
        }

        // Completion feedback closes itself; its timer must not close a new recording HUD.
        let completing = try Scenario(root: root)
        try await record(completing)
        precondition(!completing.events.contains("hideHUD") && completing.openedResults == 0)
        let reentering = try Scenario(root: root)
        try await record(reentering)
        reentering.events.removeAll()
        reentering.app.startRecording(mode: .raw)
        try await waitFor("recording during previous feedback timeout") { reentering.app.isRecording }
        try await Task.sleep(for: .milliseconds(2_600))
        precondition(completing.events.filter { $0 == "hideHUD" }.count == 1 && completing.openedResults == 0,
                     "Voice completion must dismiss its HUD without opening a result window")
        precondition(reentering.app.isRecording && !reentering.events.contains("hideHUD") && reentering.openedResults == 0,
                     "Previous completion timer must not hide a new recording HUD")
        completing.app.shutdown()
        reentering.app.shutdown()

        // Retrying recognition follows normal delivery, while keeping Always preview effective.
        for preview in [false, true] {
            let scenario = try Scenario(root: root)
            scenario.app.preferences.alwaysPreview = preview
            scenario.app.asr.transcripts = [.failure(ASRError.isolatedFailure), .success("隔离重试结果")]
            try await record(scenario)
            precondition(scenario.app.canRetryTranscription && scenario.openedResults == 0)
            scenario.events.removeAll()
            scenario.app.retryFromHUD()
            try await waitFor("recognition retry") { !scenario.app.busy }
            precondition(Array(scenario.events.prefix(3)) == ["target", "hideWindows", "showHUD"])
            precondition(scenario.app.result?.output == "隔离重试结果" && scenario.app.result?.imageName == nil)
            precondition(scenario.openedResults == (preview ? 1 : 0))
            precondition(scenario.app.delivery.delivered.count == (preview ? 0 : 1))
            scenario.app.shutdown()
        }

        let annotation = try Scenario(root: root)
        try await record(annotation, attaching: true)
        precondition(annotation.app.result?.imageName == annotation.old.imageName)
        precondition(annotation.openedResults == 1 && annotation.app.delivery.delivered.isEmpty)
        precondition(!annotation.events.contains("target") && annotation.events.first == "hideWindows")
        precondition(FileManager.default.fileExists(atPath: annotation.oldImage.path))
        annotation.app.shutdown()

        // No-speech failures have no retained audio, so HUD retry starts recording again.
        let silentAnnotation = try Scenario(root: root)
        silentAnnotation.app.recorder.hasSpeech = false
        try await record(silentAnnotation, attaching: true)
        precondition(silentAnnotation.app.hudSnapshot.phase == .failed)
        precondition(!silentAnnotation.app.canRetryTranscription && silentAnnotation.openedResults == 0)
        silentAnnotation.app.recorder.hasSpeech = true
        silentAnnotation.app.retryFromHUD()
        try await waitFor("annotation recording retry") { silentAnnotation.app.isRecording }
        silentAnnotation.app.stopRecording()
        try await waitFor("annotation retry finished") { !silentAnnotation.app.busy }
        precondition(silentAnnotation.app.result?.imageName == silentAnnotation.old.imageName)
        precondition(silentAnnotation.openedResults == 1 && silentAnnotation.app.delivery.delivered.isEmpty)
        silentAnnotation.app.shutdown()

        let cancelled = try Scenario(root: root)
        cancelled.app.takeScreenshot()
        try await waitFor("selection cancelled") { !cancelled.app.busy }
        precondition(cancelled.openedResults == 0 && !cancelled.events.contains("showHUD"))
        precondition(Array(cancelled.events.prefix(2)) == ["hideWindows", "hideHUDImmediately"])
        try cancelled.assertOldContentIntact()
        cancelled.app.shutdown()

        for failure in [CaptureService.Failure.permissionRequired, .captureFailed] {
            let scenario = try Scenario(root: root)
            scenario.app.capture.nextFailure = failure
            scenario.app.takeScreenshot()
            try await waitFor("capture failure") { !scenario.app.busy }
            let hud = scenario.app.hudSnapshot
            precondition(hud.phase == .failed && hud.canRetry && !hud.canShowResult)
            precondition(hud.retryTitle == "重试截图" && (hud.settingsTitle != nil) == (failure == .permissionRequired))
            precondition(scenario.openedResults == 0 && scenario.events.contains("showHUD"))
            try scenario.assertOldContentIntact()
            let newImage = try scenario.newImage()
            scenario.app.capture.nextFailure = nil
            scenario.app.capture.nextURL = newImage
            scenario.app.retryFromHUD()
            try await waitFor("capture retry") { !scenario.app.busy }
            precondition(scenario.app.capture.calls == 2 && scenario.app.recorder.startCount == 0)
            precondition(scenario.openedResults == 0 && scenario.openedScreenshots == [newImage])
            precondition(scenario.app.result?.imageName == newImage.lastPathComponent)
            precondition(scenario.app.isImageOnlyResult, "A new capture must open the image-only editor")
            let openedBeforeCompletion = scenario.openedResults
            scenario.app.completeScreenshotEditing()
            precondition(scenario.events.suffix(2) == ["hideWindows", "showHUD"] && scenario.openedResults == openedBeforeCompletion,
                         "Completing image editing closes the editor without opening a text result")
            precondition(scenario.app.status == "图片已复制，可直接粘贴。" && scenario.app.delivery.delivered.isEmpty)
            let receipt = scenario.app.hudSnapshot
            precondition(receipt.title == "图片已复制" && receipt.transcript.isEmpty && !receipt.canShowResult)
            scenario.app.showResult()
            precondition(scenario.openedResults == 1 && scenario.openedScreenshots == [newImage],
                         "Latest Result must preview a stored screenshot without opening the editor")
            scenario.app.editResultScreenshot()
            precondition(scenario.openedResults == 1 && scenario.openedScreenshots == [newImage, newImage])
            scenario.app.shutdown()
        }

        // A cancelled OS response must not replace a newer capture, reopen a window, or leak its file.
        let late = try Scenario(root: root)
        let staleImage = try late.newImage()
        late.app.capture.holdResponse = true
        late.app.takeScreenshot()
        try await waitFor("pending selection") { late.app.capture.pending != nil }
        late.app.cancel()
        try late.assertOldContentIntact()
        precondition(late.openedResults == 0)
        late.app.capture.holdResponse = false
        let latestImage = try late.newImage()
        late.app.capture.nextURL = latestImage
        late.app.takeScreenshot()
        try await waitFor("new selection") { !late.app.busy }
        let latestResultID = late.app.result?.id
        late.app.capture.completeHeld(with: staleImage)
        try await waitFor("late selection discarded") { late.app.capture.deleted.contains(staleImage) }
        precondition(late.app.result?.id == latestResultID && late.app.result?.imageName == latestImage.lastPathComponent)
        precondition(late.openedResults == 0 && late.openedScreenshots == [latestImage])
        precondition(!FileManager.default.fileExists(atPath: staleImage.path))
        late.app.shutdown()

        print("Interaction checks passed against production AppModel: immediate target tracking stop on cancellation, finish and recapture with a late delivery retained; sleep/session interruption and recovery with shortcut suspension preserved, live preview revisions, cancellation/reentry and final-only delivery, target-before-hide, voice/retry delivery, timed HUD dismissal and recording reentry, Always preview, explicit image annotation, capture cancellation/failures/retry, and cancelled late capture after reentry. Only isolated files and external-service substitutes used; no microphone, permissions, clipboard, Keychain or API calls.")
    }

    private static func checkStudio(root: URL) async throws {
        var preferences = AppPreferences()
        preferences.bindings[.result] = ShortcutAction.studio.defaults
        precondition(preferences.activeBindings[.studio] == nil)
        precondition(preferences.activeBindings[.studioVoice] == ShortcutAction.studioVoice.defaults)
        preferences.assign(nil, to: .studioVoice)
        let persisted = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(preferences))
        precondition(persisted.activeBindings[.studioVoice] == nil && persisted.bindings[.studioVoice] == nil)
        let scenario = try Scenario(root: root)
        let app = scenario.app
        let command = "插入我的周报"
        precondition(app.saveSnippets([VoiceSnippet(name: "周报", text: "不能展开")]))
        app.preferences.contextCorrectionModes = [.raw]
        app.preferences.alwaysPreview = true
        app.openStudio = { [weak scenario] in scenario?.events.append("studio") }
        app.hotkeys.onPress?(.studio, 0)
        precondition(scenario.events.last == "studio" && app.studio.documents.isEmpty)
        app.asr.transcripts = [.success(command), .success("替换"), .failure(ASRError.isolatedFailure),
                               .success("重试"), .success("保留口述"), .success("过期重录")]
        func dictate(_ old: StudioBlock? = nil, during: () -> Void = {}) async throws {
            if let old { app.toggleStudioVoice(replacing: old) } else { app.hotkeys.onPress?(.studioVoice, 1) }
            try await waitFor("Studio recording") { app.isRecording }
            precondition(app.recordingToStudio && app.hudSnapshot.studio)
            app.hotkeys.onPress?(.record, 1.1)
            app.hotkeys.onRelease?(.record, 1.2)
            precondition(app.isRecording && app.recordingToStudio)
            during()
            app.hotkeys.onPress?(.studioVoice, 2)
            try await waitFor("Studio transcription") { !app.busy }
        }
        try await dictate()
        guard let first = app.studio.selected, let note = first.blocks.first else { preconditionFailure() }
        precondition(note.kind == .voice && note.text == command && !app.studio.hasPendingChanges)
        try await dictate(note)
        precondition(app.studio.selected?.blocks.first?.id == note.id && app.studio.selected?.blocks.first?.text == "替换")
        try await dictate()
        precondition(app.canRetryStudioTake && app.studio.selected?.blocks.count == 1)
        app.retryTranscription()
        try await waitFor("Studio retry") { !app.busy }
        precondition(app.studio.selected?.blocks.map(\.text) == ["替换", "重试"])
        try await dictate { precondition(app.studio.create(title: "第二份")) }
        precondition(app.unsavedTake == "保留口述" && app.studio.selected?.blocks.isEmpty == true)
        app.unsavedTake = nil
        app.studio.select(first.id)
        try await dictate(app.studio.selected!.blocks[0]) { app.studio.update { $0.blocks[0].text = "手改" } }
        precondition(app.unsavedTake == "过期重录" && app.studio.selected?.blocks.first?.text == "手改")
        app.unsavedTake = nil
        app.toggleStudioVoice()
        try await waitFor("Studio cancel") { app.isRecording }
        app.cancel()
        try scenario.assertOldContentIntact()
        precondition(scenario.openedResults == 0 && !scenario.events.contains("hideWindows"))
        precondition(app.delivery.delivered.isEmpty && app.delivery.capturedTargets.isEmpty)
        precondition(app.addToStudio(kind: .feedback, text: "反馈内容"))
        app.unsavedTake = "等待确认归属"
        app.clearTemporaryContent()
        precondition(app.unsavedTake == "等待确认归属")
        app.unsavedTake = nil
        app.shutdown()
        let restored = AppModel()
        precondition(restored.studio.documents.count == 2 && restored.studio.selectedID == first.id)
        precondition(restored.studio.selected?.blocks.map(\.text) == ["手改", "重试", "反馈内容"] && restored.result == nil)
        restored.shutdown()
        print("V2.3 Studio passed: shortcuts, independent dictation, retry, cancel, re-record, stale edits, document switches, clear and restart.")
    }

    private static func checkVoiceSnippets(root: URL) async throws {
        let command = "插入我的验收模板。"
        let body = "  环境：Mac\n\n  步骤：\t手动确认 ✅\n"
        var item = VoiceSnippet(name: "验收模板", text: body)
        let english = VoiceSnippet(name: "Weekly Report", text: "Insert my weekly report.")
        let items = [item, english]
        precondition(VoiceSnippet.match("  插入我的 验收模板。 ", in: items) == item)
        precondition(VoiceSnippet.match("INSERT MY   weekly report.", in: items) == english)
        for raw in ["验收模板", "插入验收模板", "请插入我的验收模板", "不是插入我的验收模板。", "插入我的验收模板吗？",
                    "插入我的验收模板？", "“插入我的验收模板”", "插入我的验收模板，然后修改", "插入我的\n验收模板",
                    "insert myweekly report", "Insert my weekly report?", "Do not insert my weekly report."] {
            precondition(VoiceSnippet.match(raw, in: items) == nil)
        }
        precondition(VoiceSnippet.match(command, in: [item, item]) == nil)
        precondition(!VoiceSnippet.validLibrary(items + [VoiceSnippet(name: "weekly  REPORT", text: body)]))
        precondition(!VoiceSnippet.validLibrary([VoiceSnippet(name: "？", text: body)]))
        precondition(!VoiceSnippet.validLibrary([VoiceSnippet(name: "空白", text: "  \n")]))
        precondition(!VoiceSnippet.validLibrary([VoiceSnippet(name: "过长", text: String(repeating: "文", count: 8_001))]))
        let scenario = try Scenario(root: root)
        let app = scenario.app
        precondition(app.snippets.isEmpty && app.saveSnippets(items))
        precondition(!app.saveSnippets(items + items) && app.snippets == items)
        app.preferences.speechLearningEnabled = true
        app.preferences.contextCorrectionModes = [.raw]
        if let endpoint = ProcessInfo.processInfo.environment["TESS_TEST_TEXT_URL"] {
            var config = APIPreset.all.first { $0.id == "ollama" }!.configuration()
            config.baseURL = endpoint
            config.modelID = "slow" // Entering the service would time out the check.
            precondition(app.configurations.save(config))
            let saved = app.configurations.configurations[0]
            precondition(app.configurations.markTested(saved, result: TextResult(original: "样例", output: "结果", modelID: "slow")))
            precondition(app.configurations.setCurrent(saved.id))
        }
        app.asr.transcripts = [.success(command)]
        try await record(scenario)
        precondition(app.result?.origin == "snippet" && app.result?.original == command)
        precondition(app.result?.output.utf8.elementsEqual(body.utf8) == true)
        precondition(app.delivery.delivered.isEmpty && scenario.openedResults == 1 && !app.hudSnapshot.includesEditing)
        precondition(!app.canSubmitSpeechEdit && app.result?.speechBaseline == nil && app.asr.contexts.allSatisfy { $0 == nil })
        app.reprocess()
        precondition(!app.busy && app.result?.output == body)
        app.editOutput("改过的模板")
        precondition(app.snippets == items && app.learningReview == nil)
        app.useOriginal()
        precondition(app.result?.output == command)

        item.previewFirst = false
        precondition(app.saveSnippets([item]))
        app.asr.transcripts = [.success(command), .failure(ASRError.isolatedFailure), .success(command)]
        try await record(scenario)
        precondition(app.delivery.delivered == [body] && app.preferences.correctsContext(for: .raw))
        try await record(scenario)
        precondition(app.canRetryTranscription)
        app.preferences.alwaysPreview = true
        app.retryTranscription()
        try await waitFor("retry respects newly enabled preview") { !app.busy }
        precondition(app.result?.output == body && app.delivery.delivered == [body] && scenario.openedResults == 2)

        app.preferences.contextCorrectionModes = []
        app.preferences.alwaysPreview = false
        app.asr.transcripts = [.success(command), .success(command)]
        app.startRecording(localPreview: true)
        try await waitFor("local trial started") { app.isRecording }
        app.stopRecording()
        try await waitFor("local trial finished") { !app.busy }
        precondition(app.result?.output == command && app.delivery.delivered == [body])
        app.startRecording()
        try await waitFor("before revocation") { app.isRecording }
        item.enabled = false
        precondition(app.saveSnippets([item]))
        app.stopRecording()
        try await waitFor("revoked mid-session") { !app.busy }
        precondition(app.delivery.delivered == [body, command] && app.result?.origin == "voice")
        item.enabled = true
        precondition(app.saveSnippets([item]))
        app.newText()
        app.editManualText(command)
        app.processManual()
        try await waitFor("manual command stays literal") { !app.busy }
        precondition(app.result?.origin == "manual" && app.result?.output == command)
        app.clearTemporaryContent()
        app.shutdown()
        let restored = AppModel()
        precondition(restored.snippets == [item] && restored.result == nil)
        precondition(restored.saveSnippets([]))
        restored.shutdown()

        let attached = try Scenario(root: root)
        precondition(attached.app.saveSnippets(items))
        attached.app.asr.transcripts = [.success(command)]
        try await record(attached, attaching: true)
        precondition(attached.app.result?.origin == "screenshot" && attached.app.result?.output == command)
        attached.app.shutdown()
        print("V2.2 snippets passed: exact commands, local preview, direct delivery, retry, revocation, screenshot and manual isolation, persistence.")
    }

    private static func checkVocabularyProjects(root: URL) async throws {
        let scenario = try Scenario(root: root)
        let app = scenario.app
        let original = SpeechVocabulary(enabled: true, scene: "默认场景", words: [SpeechWord(spelling: "DefaultWord")])
        precondition(app.saveVocabulary(original))
        let a = VocabularyProject(name: "项目 A", vocabulary: SpeechVocabulary(enabled: true, scene: "场景 A"))
        let b = VocabularyProject(name: "项目 B", vocabulary: SpeechVocabulary(enabled: true, scene: "场景 B"))
        precondition(app.saveProjects(VocabularyProjects(projects: [a, b], selectedID: a.id)))
        precondition(app.saveWord(SpeechWord(spelling: "PRD", meaning: "产品需求", aliases: ["PLD"])))
        precondition(app.preferences.speechVocabulary == original)
        app.asr.transcripts = [.success("第一段"), .success("第二段"), .success("第三段")]
        app.startRecording()
        try await waitFor("project A") { app.isRecording }
        var library = app.vocabularyProjects
        library.selectedID = b.id
        precondition(app.saveProjects(library) && app.currentVocabulary == b.vocabulary)
        app.stopRecording()
        try await waitFor("project switch between start and final") { !app.busy }
        precondition(app.asr.contexts.allSatisfy { $0 == "背景：场景 A\nPRD（产品需求）" })
        try await record(scenario)
        precondition(app.asr.contexts.last! == "背景：场景 B")
        var off = app.currentVocabulary
        off.enabled = false
        precondition(app.saveVocabulary(off))
        try await record(scenario)
        precondition(app.asr.contexts.last! == nil && app.preferences.speechVocabulary == original)
        app.clearTemporaryContent()
        app.shutdown()
        let restored = AppModel()
        precondition(restored.currentVocabulary == off && restored.vocabularyProjects.selectedID == b.id)
        precondition(restored.vocabularyProjects.projects.first?.vocabulary.words.first?.spelling == "PRD")
        var next = restored.vocabularyProjects
        next.selectedID = nil
        precondition(restored.saveProjects(next) && restored.currentVocabulary == original)
        next.selectedID = UUID()
        precondition(!restored.saveProjects(next) && restored.currentVocabulary == original)
        if let endpoint = ProcessInfo.processInfo.environment["TESS_TEST_TEXT_URL"] {
            var config = APIPreset.all.first { $0.id == "ollama" }!.configuration()
            config.baseURL = endpoint
            config.modelID = "project-check"
            precondition(restored.configurations.save(config))
            let saved = restored.configurations.configurations[0]
            precondition(restored.configurations.markTested(saved, result: TextResult(original: "样例", output: "结果", modelID: "project-check")))
            precondition(restored.configurations.setCurrent(saved.id))
            restored.preferences.contextCorrectionModes = [.raw]
            next.selectedID = a.id
            precondition(restored.saveProjects(next))
            restored.newText()
            restored.editManualText("项目 PRD")
            restored.processManual()
            try await waitFor("active project material") { !restored.busy }
            precondition(restored.result?.correction?.corrected == "项目 PRD")
            restored.asr.transcripts = [.success("项目已切换"), .failure(ASRError.isolatedFailure), .success("撤销校正")]
            restored.startRecording()
            try await waitFor("recording before project change") { restored.isRecording }
            next.selectedID = b.id
            precondition(restored.saveProjects(next))
            restored.stopRecording()
            try await waitFor("neither old nor new project sent") { !restored.busy }
            precondition(restored.result?.correction?.corrected == "项目已切换")
            restored.startRecording()
            try await waitFor("recording before retry") { restored.isRecording }
            restored.stopRecording()
            try await waitFor("transcription failed") { restored.canRetryTranscription }
            restored.preferences.contextCorrectionModes = []
            restored.retryTranscription()
            try await waitFor("retry without correction") { !restored.busy }
            precondition(restored.result?.output == "撤销校正" && restored.result?.correction == nil)
            precondition(restored.result?.message == nil)
        }
        restored.shutdown()

        let file = app.directory.appendingPathComponent("voice-snippets.json")
        let invalid = try JSONEncoder().encode([VoiceSnippet(name: "重复", text: "一"), VoiceSnippet(name: "重复", text: "二")])
        try invalid.write(to: file)
        let damaged = AppModel()
        precondition(damaged.snippets.isEmpty && damaged.storageNotice != nil && damaged.saveSnippets([]))
        let backup = file.deletingLastPathComponent().appendingPathComponent("Recovery")
        let copies = try FileManager.default.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil)
        let retained = try Data(contentsOf: copies.first { $0.lastPathComponent.hasSuffix("-voice-snippets.json") }!)
        precondition(retained == invalid)
        damaged.shutdown()
        let failed = try Scenario(root: root)
        for name in ["voice-snippets.json", "vocabulary-projects.json"] {
            try FileManager.default.createDirectory(at: failed.app.directory.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        precondition(!failed.app.saveSnippets([VoiceSnippet(name: "周报", text: "未保存")]))
        precondition(!failed.app.saveProjects(library))
        precondition(failed.app.snippets.isEmpty && failed.app.vocabularyProjects.projects.isEmpty && failed.app.librarySaveFailed)
        failed.app.shutdown()
        print("V2.2 project selection passed: isolated recording snapshot, disabled vocabulary, restart, fallback and recovery.")
    }

    private static func checkSpeechOptimizations(root: URL) async throws {
        let scenario = try Scenario(root: root)
        precondition(scenario.app.preferences.speechVocabulary == nil && scenario.app.preferences.contextCorrectionModes == nil)
        let vocabulary = SpeechVocabulary(enabled: true, scene: "产品需求", words: [SpeechWord(spelling: "PRD", meaning: "产品需求文档", aliases: ["PLD"])])
        precondition(scenario.app.saveVocabulary(vocabulary))
        scenario.app.startRecording(mode: .raw)
        try await waitFor("vocabulary preview") { scenario.app.asr.partialCalls > 0 }
        let firstContext = scenario.app.asr.contexts[0]
        var changed = vocabulary; changed.scene = "下一次录音"; changed.words = []
        precondition(scenario.app.saveVocabulary(changed))
        scenario.app.stopRecording()
        try await waitFor("vocabulary final") { !scenario.app.busy }
        precondition(scenario.app.asr.contexts.allSatisfy { $0 == firstContext }, "Preview and final must share the recording-start vocabulary")
        precondition(firstContext?.contains("PRD") == true && firstContext?.contains("PLD") == false)
        scenario.app.shutdown()

        let history = try Scenario(root: root)
        history.app.startRecording(mode: .raw)
        try await waitFor("history recording") { history.app.isRecording }
        history.app.recorder.previewSamples = 192_000
        try await waitFor("first completed chunk") { history.app.liveTranscript == "第一段转录" }
        try await waitFor("second preview chunk") { history.app.liveTranscript == "第一段转录 第一段修正后的转录" }
        history.app.stopRecording()
        precondition(history.app.hudSnapshot.transcript.contains("第一段转录"), "Finalization must keep readable draft text")
        try await waitFor("complete history") { !history.app.busy }
        precondition(history.app.hudSnapshot.transcript == history.app.result?.output)
        precondition(history.app.delivery.delivered == ["隔离语音结果"])
        history.app.shutdown()

        let unavailable = try Scenario(root: root)
        unavailable.app.preferences.contextCorrectionModes = [.raw]
        try await record(unavailable)
        precondition(unavailable.app.delivery.delivered == ["隔离语音结果"] && unavailable.app.result?.message?.isEmpty == false,
                     "No configured correction service must retain and deliver the original once")
        unavailable.app.shutdown()

        guard let endpoint = ProcessInfo.processInfo.environment["TESS_TEST_TEXT_URL"] else { return }
        let processing = try Scenario(root: root)
        precondition(processing.app.saveVocabulary(vocabulary))
        processing.app.preferences.contextCorrectionModes = [.raw]
        var configuration = APIPreset.all.first { $0.id == "ollama" }!.configuration()
        configuration.baseURL = endpoint; configuration.modelID = "slow"
        precondition(processing.app.configurations.save(configuration))
        let saved = processing.app.configurations.configurations[0]
        precondition(processing.app.configurations.markTested(saved, result: TextResult(original: "样例", output: "结果", modelID: "slow")))
        precondition(processing.app.configurations.setCurrent(saved.id))
        processing.app.asr.transcripts = [.success("产品需求 PLD")]
        processing.app.startRecording(mode: .raw)
        try await waitFor("correction recording") { processing.app.isRecording }
        processing.app.stopRecording()
        try await waitFor("correction processing") { processing.app.isTextProcessing }
        precondition(processing.app.hudSnapshot.canUseOriginal)
        processing.app.useOriginal()
        processing.app.useOriginal()
        try await waitFor("immediate original") { !processing.app.busy }
        precondition(processing.app.delivery.delivered == ["产品需求 PLD"] && processing.app.result?.output == "产品需求 PLD")
        processing.app.preferences.contextCorrectionModes = []
        processing.app.asr.transcripts = [.success("新会话原文")]
        try await record(processing)
        try await Task.sleep(for: .milliseconds(150))
        precondition(processing.app.delivery.delivered == ["产品需求 PLD", "新会话原文"] && processing.app.result?.output == "新会话原文",
                     "Cancelled correction must not deliver twice or overwrite the next recording")
        processing.app.shutdown()
    }
}
