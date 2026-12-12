import Foundation
import Observation
import SwiftUI

/// Short local dictation for a specific screenshot item, question or revision request.
@MainActor @Observable final class PanelDictation {
    enum Phase { case idle, preparing, recording, transcribing }
    private(set) var phase: Phase = .idle
    private weak var app: AppModel?
    private let recorder = AudioRecorder()
    private var generation: UUID?
    private var job: Task<Void, Never>?
    private var model: ASRModel?
    private var language: String?
    private var deliver: ((String) -> Void)?
    private var reportError: ((String) -> Void)?

    init(app: AppModel) { self.app = app }

    func start(onText: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
        cancel()
        guard let app, !app.busy, app.activePanelDictation == nil else {
            onError(ASRError.busy.localizedDescription)
            return
        }
        guard app.asr.isReady(app.asr.selectedModel) else {
            onError(ASRError.modelNotReady.localizedDescription)
            return
        }
        let id = UUID()
        generation = id
        app.activePanelDictation = self
        deliver = onText
        reportError = onError
        phase = .preparing
        recorder.selectedDeviceID = app.recorder.selectedDeviceID
        recorder.onLimit = { [weak self] in self?.stop() }
        recorder.onError = { [weak self] in self?.fail($0, id: id) }
        model = app.asr.selectedModel
        language = app.preferences.recognitionLanguage == "auto" ? nil : app.preferences.recognitionLanguage
        // Start the microphone before loading the model so the first words are retained.
        job = Task {
            do {
                try await recorder.start(sessionID: id)
                guard generation == id else { return }
                phase = .recording
            } catch { fail(error, id: id) }
        }
    }

    func stop() {
        guard phase == .recording, let id = generation, let app, let audio = recorder.stop() else {
            if phase == .preparing { cancel() }
            return
        }
        phase = .transcribing
        job = Task {
            do {
                guard audio.hasSpeech else { throw ASRError.silence }
                try await app.asr.prepare(model: model)
                try Task.checkCancellation()
                let text = try await app.asr.transcribe(audio, sessionID: id, language: language, model: model)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard generation == id else { return }
                guard !text.isEmpty else { throw ASRError.silence }
                let receive = deliver
                reset()
                receive?(text)
            } catch { fail(error, id: id) }
        }
    }

    func cancel() {
        guard generation != nil else { return }
        job?.cancel()
        if phase == .transcribing { app?.asr.cancel() }
        reset()
    }

    private func fail(_ error: Error, id: UUID) {
        guard generation == id else { return }
        let report = reportError
        reset()
        report?(error.localizedDescription)
    }

    private func reset() {
        generation = nil
        recorder.cancel()
        job = nil
        deliver = nil
        reportError = nil
        if app?.activePanelDictation === self { app?.activePanelDictation = nil }
        phase = .idle
    }
}

extension AppModel {
    func makePanelDictation() -> PanelDictation { PanelDictation(app: self) }
}

extension PanelDictation {
    /// Only this small view observes the recorder's rapidly changing meter.
    struct Spirit: View {
        let dictation: PanelDictation
        @Environment(\.accessibilityReduceMotion) private var reducedMotion

        private var phase: HUDPhase? {
            switch dictation.phase {
            case .idle: nil
            case .preparing: .preparing
            case .recording: .recording
            case .transcribing: .transcribing
            }
        }

        var body: some View {
            if let phase {
                let metering = phase == .recording && !reducedMotion
                LiveRecordingSpirit(phase: phase, elapsed: metering ? dictation.recorder.elapsed : 0,
                                    level: metering ? Double(dictation.recorder.level) : 0,
                                    quiet: !metering || dictation.recorder.isQuiet,
                                    reducedMotion: reducedMotion, isVisible: true, session: dictation.generation)
                    .frame(width: 32, height: 26)
            }
        }
    }
}
