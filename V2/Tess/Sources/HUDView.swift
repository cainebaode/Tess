import SwiftUI

enum HUDPhase: Equatable, Sendable {
  case preparing, recording, transcribing, processing, delivering
  case copied, completed, failed, cancelled, selectingTarget

  var isBusy: Bool {
    switch self {
    case .preparing, .recording, .transcribing, .processing, .delivering, .selectingTarget: true
    default: false
    }
  }
}

struct HUDSnapshot: Equatable, Sendable {
  var phase: HUDPhase
  var title: String
  var subtitle: String = ""
  var mode: String = ""
  var elapsed: TimeInterval = 0
  var levels: [Float] = []
  var isSilent = false
  var canRetry = false
  var isEnglish = false
  var includesEditing = true
  var canShowResult = true
  var confirmTitle: String? = nil
  var retryTitle: String? = nil
  var settingsTitle: String? = nil
  var transcript = ""
  var sessionID: UUID? = nil
  var hasHeardSpeech = false
  var canUseOriginal = false
  var livePreviewUnavailable = false
  var fixedBrandColor = false
  var studio = false
}

/// One presentation for live sessions and the explicitly isolated native preview.
/// Top-anchored transitions and the quiet Reduce Motion treatment follow Talkify
/// a880149 (MIT); the Tess layout and amplitude history below are implemented here.
struct HUDView: View {
  let snapshot: HUDSnapshot
  var onStop: () -> Void = {}
  var onCancel: () -> Void = {}
  var onRetry: () -> Void = {}
  var onResult: () -> Void = {}
  var onConfirm: () -> Void = {}
  var onSettings: () -> Void = {}
  var onUseOriginal: () -> Void = {}
  var previewReduceMotion = false
  var isVisible = true
  var cardWidth: CGFloat = 400
  var transcriptHeight: CGFloat = 144
  @State var transcriptCollapsed = false

  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast
  private var reduceMotion: Bool { systemReduceMotion || previewReduceMotion }
  private var foreground: Color { SettingsTheme.hudForeground }
  private var detail: Color { foreground.opacity(contrast == .increased ? 0.95 : 0.78) }
  private var tint: Color {
    if snapshot.fixedBrandColor { return SettingsTheme.hudGreen }
    return switch snapshot.phase {
    case .failed, .cancelled: SettingsTheme.hudAmber
    case .transcribing, .processing, .delivering: SettingsTheme.hudBlue
    default: SettingsTheme.hudGreen
    }
  }

  private var symbol: String {
    switch snapshot.phase {
    case .preparing: "mic"
    case .recording: snapshot.isSilent ? "mic" : "mic.fill"
    case .transcribing: "waveform"
    case .processing: "text.alignleft"
    case .delivering: "arrow.up.right"
    case .copied: "doc.on.clipboard.fill"
    case .completed: "checkmark.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .cancelled: "xmark.circle"
    case .selectingTarget: "cursorarrow.click"
    }
  }

  private var hasStage: Bool {
    [.transcribing, .processing, .delivering].contains(snapshot.phase)
  }
  private var showsTranscript: Bool {
    hasStage || snapshot.phase == .preparing || snapshot.phase == .recording || !snapshot.transcript.isEmpty
  }
  private var transcriptLabel: String {
    switch snapshot.phase {
    case .recording where snapshot.livePreviewUnavailable:
      tr("实时转录已暂停", "Live transcript paused")
    case .recording, .preparing: tr("实时转录 · 草稿", "Live transcript · Draft")
    case .transcribing: tr("转录草稿 · 正在定稿", "Draft · Finalizing")
    case .processing: tr("转录原文", "Original transcript")
    case .failed: tr("转录草稿 · 未完成", "Draft · Incomplete")
    case .selectingTarget: tr("待粘贴的文字", "Text to paste")
    default: tr("最终文字", "Final text")
    }
  }
  private var placeholder: String {
    if snapshot.phase == .preparing { return tr("麦克风就绪后开始转录。", "Transcription starts when the microphone is ready.") }
    if snapshot.phase == .recording && snapshot.livePreviewUnavailable {
      return tr("停止录音后再识别完整内容。", "The full recording will be transcribed when you stop.")
    }
    if snapshot.hasHeardSpeech || hasStage { return tr("正在生成转录…", "Generating transcript…") }
    return tr("说话后，文字会显示在这里。", "Your speech will appear here.")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if showsTranscript {
        // Keep the scrolling text independent of the meter's frequent samples.
        HUDTranscript(text: snapshot.transcript, label: transcriptLabel, placeholder: placeholder,
                      english: snapshot.isEnglish, height: transcriptHeight, session: snapshot.sessionID,
                      collapsed: transcriptCollapsed, toggle: { transcriptCollapsed.toggle() })
          .equatable()
      }
      if snapshot.phase != .cancelled {
        HStack(spacing: 8) {
          if !snapshot.mode.isEmpty && snapshot.phase != .failed && snapshot.phase != .selectingTarget {
            Text(snapshot.mode)
              .font(.system(size: 12, weight: .medium)).foregroundStyle(detail)
              .lineLimit(1).truncationMode(.middle).help(snapshot.mode)
          }
          Spacer(minLength: 0)
          actions
        }
        .frame(minHeight: 34)
      }
    }
    .padding(16)
    .frame(width: cardWidth, alignment: .topLeading)
    .background {
      let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
      shape.fill(.regularMaterial)
        .overlay { shape.fill(SettingsTheme.hudBackground.opacity(opaque || contrast == .increased ? 1 : 0.93)) }
        .overlay {
          shape.fill(LinearGradient(colors: [tint.opacity(0.085), .clear],
                                    startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
          let amplitude = snapshot.phase == .recording ? Double(snapshot.levels.last ?? 0) : 0
          shape.strokeBorder(tint.opacity(contrast == .increased ? 0.75 : 0.30 + amplitude * 0.45),
                             lineWidth: contrast == .increased ? 2 : 1)
        }
        .shadow(color: .black.opacity(0.26), radius: 12, y: 5)
    }
    .foregroundStyle(foreground)
    .accessibilityElement(children: .contain)
    .onChange(of: snapshot.sessionID) { _, new in
      if new != nil { transcriptCollapsed = false }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 10) {
        LiveRecordingSpirit(phase: snapshot.phase, elapsed: snapshot.elapsed,
                            level: Double(snapshot.levels.last ?? 0), quiet: snapshot.isSilent,
                            reducedMotion: reduceMotion, isVisible: isVisible, session: snapshot.sessionID)
          .frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 4) {
          Text(snapshot.title)
            .font(.system(size: 15, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
          if !snapshot.subtitle.isEmpty {
            Text(snapshot.subtitle)
              .font(.system(size: 12))
              .foregroundStyle(detail)
              .lineLimit(showsTranscript ? (hasStage || snapshot.phase == .recording ? 3 : 5) : nil)
              .fixedSize(horizontal: false, vertical: true)
              .help(snapshot.subtitle)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if snapshot.phase == .recording {
          recordingClock
        } else {
          Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium)).foregroundStyle(tint)
            .frame(width: 30, height: 30).accessibilityHidden(true)
        }
      }
      .frame(minHeight: showsTranscript ? (hasStage || snapshot.phase == .recording ? 68 : 103) : 44)
      if snapshot.phase == .recording || hasStage {
        Group {
          if snapshot.phase == .recording {
            amplitudeHistory
              .id(snapshot.sessionID)
              .transition(reduceMotion ? .identity : .modifier(active: WaveClosure(scale: 0.08),
                                                               identity: WaveClosure(scale: 1)).combined(with: .opacity))
          } else { processingStage.transition(reduceMotion ? .identity : .opacity) }
        }
        .frame(height: 28)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: snapshot.phase)
      }
    }
  }

  private var recordingClock: some View {
    let clock = HUDRecordingClock(elapsed: snapshot.elapsed)
    return VStack(alignment: .trailing, spacing: 3) {
      HStack(spacing: 5) {
        Image(systemName: clock.isWarning ? "timer" : symbol).font(.system(size: 12, weight: .semibold))
        Text(clock.text).font(.system(size: 14, weight: .semibold)).monospacedDigit()
      }
      if clock.isWarning {
        Text(tr("剩余时间", "Time left")).font(.system(size: 11, weight: .medium))
      }
    }
    .foregroundStyle(clock.isWarning ? Color.orange : tint)
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(clock.isWarning ? tr("剩余时间", "Time left") : tr("录音时长", "Recording duration"))
    .accessibilityValue(clock.text)
  }

  /// Real RMS samples in chronological order. No synthetic activity in silence.
  private var amplitudeHistory: some View {
    let recent = snapshot.levels.suffix(32)
    let values = Array(repeating: Float.zero, count: 32 - recent.count) + recent
    return HStack(spacing: 12) {
      if reduceMotion {
        // A stationary segmented level indicator avoids the moving history trace.
        let level = Int(((values.last ?? 0) * 12).rounded(.up))
        HStack(spacing: 3) {
          ForEach(0..<12, id: \.self) { i in
            Capsule().fill(i < level ? tint : foreground.opacity(0.18)).frame(height: 5)
          }
        }
      } else {
        HStack(spacing: 0) {
          ForEach(values.indices, id: \.self) { index in
            Capsule().fill(tint)
              .opacity(0.28 + Double(index) / 31 * 0.72)
              .frame(width: 4.5, height: 3 + CGFloat(min(1, max(0, values[index]))) * 24)
              .frame(maxWidth: .infinity)
          }
        }
        .animation(.linear(duration: 0.032), value: values)
      }
      if snapshot.isSilent {
        Text(tr("等待声音", "Waiting for speech")).font(.system(size: 11, weight: .medium))
          .foregroundStyle(detail).fixedSize()
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(snapshot.isSilent ? tr("等待声音", "Waiting for speech") : tr("麦克风音量", "Microphone level"))
  }

  private var processingStage: some View {
    let phases: [HUDPhase] = snapshot.includesEditing ? [.transcribing, .processing, .delivering] : [.transcribing, .delivering]
    return HStack(spacing: 9) {
      ForEach(phases, id: \.self) { phase in
        if phase != .transcribing {
          Capsule().fill(foreground.opacity(0.18)).frame(height: 1)
        }
        let current = phase == snapshot.phase
        HStack(spacing: 5) {
          Image(systemName: current ? "circle.inset.filled" : "circle")
            .font(.system(size: 9, weight: .semibold))
          Text(stageTitle(phase)).font(.system(size: 11, weight: current ? .semibold : .medium)).lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(current ? tint : detail)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(stageTitle(snapshot.phase))
  }

  @ViewBuilder private var actions: some View {
    if snapshot.phase.isBusy {
      Button(tr("取消", "Cancel"), action: onCancel).buttonStyle(HUDButtonStyle())
      if snapshot.phase == .recording {
        Button(action: onStop) { Label(tr("停止", "Stop"), systemImage: "stop.fill") }
          .buttonStyle(HUDButtonStyle(primary: true))
      } else if snapshot.phase == .selectingTarget {
        Button(snapshot.confirmTitle ?? tr("确认位置", "Confirm"), action: onConfirm).buttonStyle(HUDButtonStyle(primary: true))
      } else if snapshot.canUseOriginal {
        Button(tr("使用原文", "Use original"), action: onUseOriginal).buttonStyle(HUDButtonStyle(primary: true))
      }
    } else {
      Button(tr("关闭", "Close"), action: onCancel).buttonStyle(HUDButtonStyle())
      if snapshot.canShowResult {
        Button(snapshot.studio ? tr("工作台", "Studio") : snapshot.phase == .failed ? tr("最近结果", "Recent result") : tr("查看结果", "View result"), action: onResult)
          .buttonStyle(HUDButtonStyle(primary: snapshot.phase != .failed))
      }
      if snapshot.canRetry {
        Button(snapshot.retryTitle ?? tr("重试", "Retry"), action: onRetry).buttonStyle(HUDButtonStyle(primary: snapshot.settingsTitle == nil))
      }
      if let title = snapshot.settingsTitle {
        Button(title, action: onSettings).buttonStyle(HUDButtonStyle(primary: true))
      }
    }
  }

  private func stageTitle(_ phase: HUDPhase) -> String {
    switch phase {
    case .transcribing: tr("本地识别", "Transcribing")
    case .processing: tr("文字整理", "Editing")
    case .delivering: tr("输出", "Delivering")
    default: ""
    }
  }

  private func tr(_ zh: String, _ en: String) -> String { snapshot.isEnglish ? en : zh }
}

private struct WaveClosure: ViewModifier {
  let scale: CGFloat
  func body(content: Content) -> some View { content.scaleEffect(x: 1, y: scale) }
}

struct HUDRecordingClock {
  let elapsed: TimeInterval
  var isWarning: Bool { elapsed >= 270 }
  var text: String {
    let seconds = isWarning ? Int(max(0, 300 - elapsed).rounded(.up)) : Int(max(0, elapsed))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
}

private struct HUDTranscript: View, Equatable {
  let text: String
  let label: String
  let placeholder: String
  let english: Bool
  let height: CGFloat
  let session: UUID?
  let collapsed: Bool
  let toggle: () -> Void
  @State private var followsLatest = true
  @State private var userScrolling = false
  @State private var hasEarlierLines = false
  @State private var hasLaterLines = false
  @Environment(\.colorSchemeContrast) private var contrast

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.text == rhs.text && lhs.label == rhs.label && lhs.placeholder == rhs.placeholder
      && lhs.english == rhs.english && lhs.height == rhs.height && lhs.session == rhs.session && lhs.collapsed == rhs.collapsed
  }

  var body: some View {
    let foreground = SettingsTheme.hudForeground
    ScrollViewReader { reader in
      VStack(alignment: .leading, spacing: collapsed ? 0 : 6) {
        HStack(spacing: 8) {
          Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(foreground.opacity(contrast == .increased ? 0.96 : 0.76))
          Spacer(minLength: 0)
          if followsLatest || collapsed {
            if !text.isEmpty {
              Text(english ? "\(text.count) chars" : "\(text.count) 字符")
                .font(.system(size: 11)).monospacedDigit()
                .foregroundStyle(foreground.opacity(contrast == .increased ? 0.95 : 0.7))
            }
          } else {
            Button {
              followsLatest = true
              reader.scrollTo("transcript-end", anchor: .bottom)
            } label: {
              Label(english ? "Latest" : "回到最新", systemImage: "arrow.down")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.hudGreen)
                .padding(.horizontal, 8).frame(height: 26)
                .background(SettingsTheme.hudGreen.opacity(0.12), in: Capsule())
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
          let toggleLabel = collapsed ? (english ? "Show transcript" : "展开文字") : (english ? "Hide transcript" : "收起文字")
          Button(action: toggle) {
            Image(systemName: collapsed ? "chevron.down" : "chevron.up")
              .font(.system(size: 11, weight: .semibold))
              .frame(width: 28, height: 28)
              .background(foreground.opacity(0.08), in: Circle())
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(toggleLabel)
          .help(toggleLabel)
        }
        .frame(height: 24)
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            Text(text.isEmpty ? placeholder : text)
              .font(.system(size: 16)).lineSpacing(4)
              .foregroundStyle(foreground.opacity(text.isEmpty && contrast != .increased ? 0.72 : 1))
              .frame(maxWidth: .infinity, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
            Color.clear.frame(height: 4).id("transcript-end")
          }
        }
        .frame(height: height)
        .mask {
          // Fade clipped fragments only on edges with actual overflow.
          LinearGradient(stops: [
            .init(color: hasEarlierLines ? .clear : .white, location: 0),
            .init(color: .white, location: 0.07),
            .init(color: .white, location: 0.93),
            .init(color: hasLaterLines ? .clear : .white, location: 1)
          ], startPoint: .top, endPoint: .bottom)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .onScrollPhaseChange { _, phase in
          userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        }
        .onScrollGeometryChange(for: HUDScrollMetrics.self) { geometry in
          HUDScrollMetrics(offset: geometry.contentOffset.y,
                           bottom: geometry.contentSize.height - geometry.containerSize.height + geometry.contentInsets.bottom)
        } action: { old, new in
          hasEarlierLines = new.offset > 1
          hasLaterLines = new.bottom - new.offset > 1
          if new.bottom <= 0 { followsLatest = true }
          else if userScrolling, abs(new.offset - old.offset) > 0.5 {
            followsLatest = new.shouldFollow(wasFollowing: followsLatest)
          }
        }
        .onChange(of: session) { _, new in
          if new != nil { followsLatest = true }
        }
        .task(id: ScrollRequest(text: text, session: session, scrolling: userScrolling)) {
          guard followsLatest, !userScrolling else { return }
          await Task.yield()
          if !Task.isCancelled, followsLatest, !userScrolling {
            reader.scrollTo("transcript-end", anchor: .bottom)
          }
        }
        // Preserve the scroll view's layout and reading position while folded.
        .frame(height: collapsed ? 0 : height, alignment: .top)
        .clipped()
        .allowsHitTesting(!collapsed)
        .accessibilityHidden(collapsed)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .background(foreground.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .strokeBorder(foreground.opacity(contrast == .increased ? 0.5 : 0.07))
    }
  }

  private struct ScrollRequest: Equatable {
    let text: String
    let session: UUID?
    let scrolling: Bool
  }
}

struct HUDScrollMetrics: Equatable {
  var offset: CGFloat
  var bottom: CGFloat
  var isAtBottom: Bool { shouldFollow(wasFollowing: false) }

  // Re-enter a smaller zone than the one used to leave, to avoid oscillation
  // when the trackpad springs back or a draft changes by one line.
  func shouldFollow(wasFollowing: Bool) -> Bool {
    bottom <= 0 || offset >= bottom - (wasFollowing ? 16 : 6)
  }
}

private struct HUDButtonStyle: ButtonStyle {
  var primary = false
  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .semibold))
      .lineLimit(1)
      .foregroundStyle(primary ? SettingsTheme.hudBackground : SettingsTheme.hudForeground)
      .padding(.horizontal, 14).frame(minWidth: 60, minHeight: 34)
      .background(primary ? SettingsTheme.hudGreen.opacity(configuration.isPressed ? 0.77 : 1)
                  : SettingsTheme.hudForeground.opacity(configuration.isPressed ? 0.22 : hovered ? 0.15 : 0.08), in: Capsule())
      .overlay { Capsule().strokeBorder(SettingsTheme.hudForeground.opacity(contrast == .increased ? 0.6 : hovered ? 0.29 : 0.04)) }
      .contentShape(Capsule())
      .onHover { hovered = $0 }
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
  }
}
