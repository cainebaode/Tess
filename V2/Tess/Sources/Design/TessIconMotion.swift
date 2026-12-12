import SwiftUI

/// Recording follows the meter's own sampling clock. Other gestures play once on entry.
struct LiveRecordingSpirit: View {
  let phase: HUDPhase
  let elapsed: TimeInterval
  let level: Double
  let quiet: Bool
  let reducedMotion: Bool
  let isVisible: Bool
  let session: UUID?
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

  var body: some View {
    Group {
      if !isVisible || reducedMotion || systemReduceMotion {
        RecordingSpirit(phase: phase, elapsed: 0, level: 0, quiet: true, reducedMotion: true)
      } else {
        switch phase {
        case .recording:
          RecordingSpirit(phase: phase, elapsed: elapsed, level: level, quiet: quiet, reducedMotion: false)
        case .preparing, .transcribing, .processing, .delivering, .completed, .copied:
          SpiritGesture(phase: phase)
            .id(phase)
            .id(session)
        case .failed, .cancelled, .selectingTarget:
          RecordingSpirit(phase: phase, elapsed: 0, level: 0, quiet: true, reducedMotion: false)
        }
      }
    }
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }
}

private struct SpiritGesture: View {
  let phase: HUDPhase
  @State private var start = Date.now

  var body: some View {
    let frames = (0...30).map { start.addingTimeInterval(Double($0) / 24) }
    TimelineView(.explicit(frames)) { context in
      RecordingSpirit(phase: phase, elapsed: max(0, context.date.timeIntervalSince(start)),
                      level: 0, quiet: true, reducedMotion: false)
    }
  }
}

enum TessIconMotion: Equatable {
  case still, listening, completed, greeting

  init(phase: HUDPhase) {
    switch phase {
    case .preparing, .recording: self = .listening
    case .completed, .copied: self = .completed
    default: self = .still
    }
  }
}

/// Fixed-size renders from the same mesh. A pose is held without a display timer.
struct TessStateIcon: View {
  var menuBar = false
  var size: CGFloat
  var motion: TessIconMotion
  var isActive = true
  var previewReduceMotion = false
  var session: UUID?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var frame = Frame.rest

  private enum Frame: Int { case rest, lean, turned, nod }
  private var canAnimate: Bool { isActive && !reduceMotion && !previewReduceMotion }

  private struct Playback: Equatable {
    var motion: TessIconMotion
    var animated: Bool
    var session: UUID?
  }

  var body: some View {
    let frames = menuBar
      ? [TessBrand.menuBar, TessBrand.menuBarLean, TessBrand.menuBarTurn, TessBrand.menuBarNod]
      : [size >= 100 ? TessBrand.mascot : TessBrand.avatar, TessBrand.avatarLean, TessBrand.avatarTurn, TessBrand.avatarNod]
    Image(nsImage: frames[canAnimate && motion != .still ? frame.rawValue : 0])
      .renderingMode(menuBar ? .template : .original)
      .resizable().interpolation(.high).scaledToFit()
      .frame(width: size, height: size)
      .accessibilityHidden(true)
      .task(id: Playback(motion: motion, animated: canAnimate, session: session)) {
        frame = .rest
        guard canAnimate else { return }
        do {
          switch motion {
          case .greeting:
            frame = .turned
            try await Task.sleep(for: .milliseconds(120))
            frame = .lean
            try await Task.sleep(for: .milliseconds(110))
            frame = .rest
          case .listening:
            frame = .lean
            try await Task.sleep(for: .milliseconds(90))
            frame = .turned
          case .completed:
            frame = .nod
            try await Task.sleep(for: .milliseconds(150))
            frame = .rest
          case .still: break
          }
        } catch { /* Replaced or hidden. The new task owns the pose. */ }
      }
  }
}
