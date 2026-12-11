import SwiftUI

/// A quiet paper surface for a group of related settings.
struct SettingsCard<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content

  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title)
        .font(.system(size: 12, weight: .semibold))
        .tracking(0.15)
        .foregroundStyle(SettingsTheme.accent)
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 6)

      VStack(alignment: .leading, spacing: 0) {
        content
      }
      .padding(.horizontal, 18)
      .padding(.bottom, 10)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(SettingsTheme.card)
        .shadow(color: Color.black.opacity(0.035), radius: 4, x: 0, y: 2)
    }
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(SettingsTheme.foreground.opacity(contrast == .increased ? 0.32 : 0.1), lineWidth: contrast == .increased ? 1 : 0.5)
        .allowsHitTesting(false)
    }
  }
}
