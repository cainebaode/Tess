import AppKit
import SwiftUI

/// Tess's warm paper surfaces, frosted chrome and forest-green brand palette.
enum SettingsTheme {
  private static func ink(_ day: Int, _ night: Int) -> NSColor {
    NSColor(name: nil) { appearance in
      let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
      return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                     blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
  }

  static let backgroundColor = ink(0xF6F7F3, 0x181E1C)
  static let background = Color(nsColor: backgroundColor)
  static let sidebar = Color(nsColor: ink(0xE8EEE6, 0x1F2A26))
  static let card = Color(nsColor: ink(0xFFFFFF, 0x25302C))
  static let foregroundColor = ink(0x17382D, 0xF0F5F0)
  static let foreground = Color(nsColor: foregroundColor)
  static let secondary = Color(nsColor: ink(0x455F55, 0xC1D0C9))
  static let muted = Color(nsColor: ink(0x5A6D63, 0xACBEB3))
  static let border = foreground.opacity(0.105)
  static let accentColor = ink(0x226448, 0x9DDBB4)
  static let accent = Color(nsColor: accentColor)
  static let onAccent = Color(nsColor: ink(0xFFFFFF, 0x123128))
  static let leaf = Color(red: 174 / 255, green: 217 / 255, blue: 120 / 255)
  static let warning = Color(nsColor: ink(0x96431C, 0xFFBA8C))
  static let hudBackground = Color(nsColor: ink(0xF4F8ED, 0x102F25))
  static let hudGreen = Color(nsColor: ink(0x376324, 0xAED978))
  static let hudBlue = Color(nsColor: ink(0x07646B, 0x78DAE4))
  static let hudAmber = Color(nsColor: ink(0x864417, 0xFFC27B))
  static let hudForeground = Color(nsColor: ink(0x1C362A, 0xF7F8ED))
}

struct SettingsWindowBackdrop: View {
  var body: some View {
    SettingsTheme.background.allowsHitTesting(false)
  }
}

struct SettingsSidebarBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque

  var body: some View {
    ZStack {
      if !opaque { SettingsDesktopMaterial() }
      SettingsTheme.sidebar.opacity(opaque ? 1 : 0.78)
    }
    .overlay(alignment: .trailing) { Rectangle().fill(SettingsTheme.border).frame(width: 0.5) }
    .allowsHitTesting(false)
  }
}

private struct SettingsDesktopMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .sidebar
    view.blendingMode = .behindWindow
    view.state = .followsWindowActiveState
    return view
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
