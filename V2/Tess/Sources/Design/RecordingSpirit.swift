import SwiftUI

/// The HUD supplies phase time and microphone amplitude. Drawing the character
/// never starts a timer or holds on to the previous recording's pose.
struct RecordingSpirit: View {
  let phase: HUDPhase
  let elapsed: TimeInterval
  let level: Double
  let quiet: Bool
  let reducedMotion: Bool

  struct Pose: Equatable {
    var lean = 0.0
    var lift = 0.0
    var stretch = 0.0
    var gazeX = 0.0
    var gazeY = 0.0
    var eyeHeight = 1.0
    var smile = 0.0
  }

  static func pose(phase: HUDPhase, elapsed: TimeInterval, level: Double, quiet: Bool,
                   reducedMotion: Bool) -> Pose {
    guard !reducedMotion else { return Pose() }
    let time = elapsed.isFinite ? max(0, elapsed) : 0
    func ease(_ fraction: Double) -> Double {
      let x = min(1, max(0, fraction))
      return x * x * (3 - 2 * x)
    }
    func blink(at center: Double, in period: Double) -> Double {
      let distance = abs(time.truncatingRemainder(dividingBy: period) - center)
      return 0.94 * ease(1 - distance / 0.11)
    }
    var pose = Pose()
    switch phase {
    case .preparing:
      let listen = ease(time / 0.38)
      pose.lean = 9 * listen
      pose.gazeX = 3 * listen
      pose.gazeY = -1.5 * listen
    case .recording:
      // The meter controls the height. A slow tilt keeps sustained vowels
      // expressive, and drops out entirely when speech pauses.
      let sound = quiet || !level.isFinite ? 0 : sqrt(min(1, max(0, level)))
      let tilt = sin(time * 4.2)
      pose.lean = 9 + 9 * sound * tilt
      pose.lift = sound * (6 + 2 * sin(time * 6.2))
      pose.stretch = sound * (0.024 + 0.04 * tilt)
      pose.gazeX = 3 + sound * tilt
      pose.gazeY = -1.5 - sound * 2
      pose.eyeHeight = quiet ? 1 : 1 - blink(at: 1.32, in: 3.9)
    case .transcribing, .processing:
      // Glance up at the transcription and settle; processing does not bounce.
      let settle = ease(time / 0.38)
      let lookAcross = ease((time - 0.54) / 0.30)
      pose.lean = 5 - 12 * settle
      pose.gazeX = (phase == .processing ? -3 : 2) * settle + 2 * lookAcross
      pose.gazeY = -4 * settle
      pose.eyeHeight = 1 - 0.94 * ease(1 - abs(time - 0.42) / 0.11)
    case .completed, .copied:
      guard time < 0.90 else { return pose }
      let crouch = sin(.pi * min(1, time / 0.15))
      let flight = sin(.pi * max(0, min(1, (time - 0.15) / 0.39)))
      let landing = sin(.pi * max(0, min(1, (time - 0.54) / 0.30)))
      pose.lift = 8 * flight
      pose.stretch = -0.12 * crouch + 0.035 * flight - 0.10 * landing
      pose.lean = -7 * flight + 8 * landing
      pose.smile = ease(time / 0.14) * (1 - ease((time - 0.68) / 0.22))
    case .delivering:
      pose.lean = 5 * ease(time / 0.18)
      pose.gazeX = 3
    case .selectingTarget:
      pose.lean = 4
      pose.gazeX = 2
    case .failed, .cancelled:
      pose.lean = -4
      pose.gazeY = 2
    }
    return pose
  }

  private static let outline = Color(red: 0.13, green: 0.32, blue: 0.20)
  private static let leaf = Color(red: 0.66, green: 0.83, blue: 0.43)
  private static let sun = Color(red: 0.80, green: 0.91, blue: 0.58)
  private static let eyes = Color(red: 0.055, green: 0.19, blue: 0.14)

  /// A single floating silhouette with Tess's curled tip on a 100-unit stage.
  private static let bodyOutline = Path { path in
    path.move(to: CGPoint(x: 54, y: 16))
    path.addCurve(to: CGPoint(x: 57, y: 26), control1: CGPoint(x: 66, y: 13), control2: CGPoint(x: 63, y: 20))
    path.addCurve(to: CGPoint(x: 64, y: 36), control1: CGPoint(x: 52, y: 33), control2: CGPoint(x: 55, y: 35))
    path.addCurve(to: CGPoint(x: 86, y: 59), control1: CGPoint(x: 80, y: 38), control2: CGPoint(x: 86, y: 48))
    path.addCurve(to: CGPoint(x: 53, y: 86), control1: CGPoint(x: 88, y: 76), control2: CGPoint(x: 74, y: 86))
    path.addCurve(to: CGPoint(x: 15, y: 60), control1: CGPoint(x: 32, y: 87), control2: CGPoint(x: 17, y: 77))
    path.addCurve(to: CGPoint(x: 45, y: 18), control1: CGPoint(x: 12, y: 43), control2: CGPoint(x: 28, y: 22))
    path.addQuadCurve(to: CGPoint(x: 54, y: 16), control: CGPoint(x: 50, y: 16.5))
    path.closeSubpath()
  }

  var currentPose: Pose {
    Self.pose(phase: phase, elapsed: elapsed, level: level, quiet: quiet, reducedMotion: reducedMotion)
  }

  var body: some View {
    let pose = currentPose
    Canvas { context, size in
      let side = min(size.width, size.height)
      let scale = side / 100
      var stage = context
      stage.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
      stage.scaleBy(x: scale, y: scale)

      let shadow = CGRect(x: 29 + pose.lift * 0.45, y: 91, width: 42 - pose.lift * 0.9, height: 4)
      stage.fill(Path(ellipseIn: shadow), with: .color(Self.outline.opacity(0.14 - pose.lift * 0.006)))
      stage.translateBy(x: 0, y: -pose.lift)

      var figure = stage
      figure.translateBy(x: 50, y: 56)
      figure.rotate(by: .degrees(pose.lean))
      figure.translateBy(x: 0, y: 28)
      figure.scaleBy(x: 1 - pose.stretch * 0.72, y: 1 + pose.stretch)
      figure.translateBy(x: -50, y: -84)
      figure.fill(Self.bodyOutline, with: .linearGradient(
        Gradient(colors: [Self.sun, Self.leaf, Color(red: 0.51, green: 0.73, blue: 0.33)]),
        startPoint: CGPoint(x: 29, y: 23), endPoint: CGPoint(x: 73, y: 88)))
      figure.stroke(Self.bodyOutline, with: .color(Self.outline.opacity(0.88)), lineWidth: 2)

      for base in [CGPoint(x: 51, y: 57), CGPoint(x: 68, y: 54.8)] {
        var eye = figure
        eye.translateBy(x: base.x + pose.gazeX, y: base.y + pose.gazeY)
        eye.rotate(by: .degrees(-9))
        if pose.smile > 0.55 {
          var lid = Path()
          lid.move(to: CGPoint(x: -3.8, y: 1))
          lid.addQuadCurve(to: CGPoint(x: 3.8, y: 1), control: CGPoint(x: 0, y: -5))
          eye.stroke(lid, with: .color(Self.eyes), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
        } else {
          let height = 11.5 * pose.eyeHeight
          eye.fill(Path(ellipseIn: CGRect(x: -3.8, y: -height / 2, width: 7.6, height: max(1.8, height))),
                   with: .color(Self.eyes))
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
