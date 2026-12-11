import SwiftUI

/// Compact, softly raised actions shared by Tess's windows.
struct SettingsButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(SettingsTheme.foreground)
      .padding(.horizontal, 12)
      .frame(minHeight: 30)
      .contentShape(Rectangle())
      .background {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(SettingsTheme.accent.opacity(configuration.isPressed ? 0.12 : isHovered && isEnabled ? 0.08 : 0.045))
          .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(SettingsTheme.foreground.opacity(0.15), lineWidth: 0.5)
      }
      .opacity(isEnabled ? 1 : 0.45)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
      .onHover { isHovered = $0 }
  }
}

struct SettingsNavigationStyle: ButtonStyle {
  var isSelected: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(isSelected ? SettingsTheme.onAccent : SettingsTheme.secondary)
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .background {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(isSelected ? SettingsTheme.accent
                : SettingsTheme.accent.opacity(configuration.isPressed ? 0.14 : isHovered ? 0.08 : 0))
      }
      .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
      .onHover { isHovered = $0 }
  }
}
