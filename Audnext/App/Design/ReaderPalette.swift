import SwiftUI
import UIKit

private extension ReaderRGB {
  var value: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
}

extension Color {
  static func adaptive(_ light: ReaderRGB, _ dark: ReaderRGB) -> Color {
    Color(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? dark.value : light.value })
  }

  static let bedtime = Color.adaptive(ReaderRGB(0x884121), ReaderRGB(0xFFBF8A))
}

extension ReaderAccent {
  var color: Color {
    switch self {
    case .system:
      // Public iOS system colors follow appearance and contrast. iOS does
      // not expose the user's wallpaper palette to third-party apps.
      Color(
        uiColor: UIColor { traits in
          var r: CGFloat = 0
          var g: CGFloat = 0
          var b: CGFloat = 0
          let blue = UIColor.systemBlue.resolvedColor(with: traits)
          guard blue.getRed(&r, green: &g, blue: &b, alpha: nil) else { return blue }
          let seed = ReaderRGB(r, g, b)
          return
            (traits.userInterfaceStyle == .dark
            ? seed.mixing(ReaderRGB(0xFFFFFF), amount: 0.57)
            : seed.mixing(ReaderRGB(0), amount: 0.19)).value
        }
      )
    case .forest: Color("Forest")
    case .ocean: Color("Ocean")
    case .iris: .adaptive(ReaderRGB(0x6950A3), ReaderRGB(0xCDBAFF))
    case .maple: .adaptive(ReaderRGB(0x944927), ReaderRGB(0xFFB58F))
    }
  }
}

extension CoverPalette {
  var color: Color { .adaptive(light, dark) }
}

private struct PlayerTintKey: EnvironmentKey { static let defaultValue = Color("Forest") }
private struct BlackBackgroundKey: EnvironmentKey { static let defaultValue = false }
private struct NightPlayerKey: EnvironmentKey { static let defaultValue = false }
private struct GlassPatternKey: EnvironmentKey { static let defaultValue = GlassPattern.grid }
private struct SoundLightKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
  var playerTint: Color {
    get { self[PlayerTintKey.self] }
    set { self[PlayerTintKey.self] = newValue }
  }
  var readerBlack: Bool {
    get { self[BlackBackgroundKey.self] }
    set { self[BlackBackgroundKey.self] = newValue }
  }
  var nightPlayer: Bool {
    get { self[NightPlayerKey.self] }
    set { self[NightPlayerKey.self] = newValue }
  }
  var glassPattern: GlassPattern {
    get { self[GlassPatternKey.self] }
    set { self[GlassPatternKey.self] = newValue }
  }
  var soundLight: Bool {
    get { self[SoundLightKey.self] }
    set { self[SoundLightKey.self] = newValue }
  }
}

struct ThemeSwatches: View {
  @Binding var selected: ReaderAccent

  var body: some View {
    ViewThatFits(in: .horizontal) {
      choices.fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity)
      ScrollView(.horizontal) { choices }
        .scrollIndicators(.hidden)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("主题色")
  }

  private var choices: some View {
    HStack(spacing: 8) {
      ForEach(ReaderAccent.allCases) { option in
        Button {
          selected = option
        } label: {
          VStack(spacing: 8) {
            Circle().fill(option.color)
              .frame(width: 34, height: 34)
              .overlay {
                if selected == option {
                  Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(Color.onForest)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
              }
            Text(option.title).font(.caption.weight(selected == option ? .bold : .regular))
              .foregroundStyle(selected == option ? Color.ink : Color.muted).lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
          }
          .frame(minWidth: 46, minHeight: 64).padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected == option ? .isSelected : [])
      }
    }
  }
}
