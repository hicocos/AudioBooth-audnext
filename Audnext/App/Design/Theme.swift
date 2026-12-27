import SwiftUI

extension Color {
  static let paper = Color("Paper")
  static var forest: Color { .accentColor }
  static let onForest = Color("OnForest")
  static let ink = Color("Ink")
  static let muted = Color("Muted")
  static let mist = Color("Mist")
  static var foam: Color { .accentColor.opacity(0.105) }
  static let rule = Color("Rule")
  static let card = Color("Card")
  static let rust = Color("Rust")
}

struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .foregroundStyle(Color.onForest)
      .frame(maxWidth: .infinity, minHeight: 52)
      .background(Color.forest, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
      .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.42)
      .contentShape(Rectangle())
  }
}

struct SymbolButton: View {
  let label: String
  let symbol: String
  let action: @MainActor () -> Void

  init(_ label: String, _ symbol: String, action: @escaping @MainActor () -> Void) {
    self.label = label
    self.symbol = symbol
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 19, weight: .medium))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(label)
  }
}

struct StatusLine: View {
  let text: String
  var retry: (@MainActor () -> Void)?

  init(_ text: String, retry: (@MainActor () -> Void)? = nil) {
    self.text = text
    self.retry = retry
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "exclamationmark.circle")
        .accessibilityHidden(true)
      Text(text).frame(maxWidth: .infinity, alignment: .leading)
      if let retry { Button("重试", action: retry).fontWeight(.semibold) }
    }
    .font(.subheadline)
    .foregroundStyle(Color.rust)
    .padding(14)
    .background(Color.rust.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
  }
}

extension View {
  func readerCard(inset: CGFloat = 16) -> some View {
    padding(inset).readerSurface()
  }

  func readerPage(_ title: String) -> some View {
    background { ReaderBackdrop() }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(.automatic, for: .navigationBar)
  }
}

private struct ReaderGlassKey: EnvironmentKey { static let defaultValue = false }
private struct ReaderMotionKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
  var readerGlass: Bool {
    get { self[ReaderGlassKey.self] }
    set { self[ReaderGlassKey.self] = newValue }
  }
  var readerMotion: Bool {
    get { self[ReaderMotionKey.self] }
    set { self[ReaderMotionKey.self] = newValue }
  }
}

struct ReaderAppearance: ViewModifier {
  let settings: ReaderSettings
  let playerOpen: Bool
  @Environment(\.dynamicTypeSize) private var systemSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  // Map account percentages to the nearest native body-text category. Keep
  // the system baseline for accessibility sizes when a smaller scale is set.
  private var textSize: DynamicTypeSize {
    let scale = settings.textPercent
    guard scale != 100, !systemSize.isAccessibilitySize || scale > 100 else { return systemSize }
    let sizes: [DynamicTypeSize] = [
      .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
      .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
    ]
    let body = [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]
    guard let base = sizes.firstIndex(of: systemSize) else { return systemSize }
    let target = body[base] * scale
    let closest = body.indices.min { abs(body[$0] * 100 - target) < abs(body[$1] * 100 - target) }
    return sizes[closest ?? base]
  }

  func body(content: Content) -> some View {
    let accent = settings.blueAccent ? Color("Ocean") : Color("Forest")
    content
      .dynamicTypeSize(textSize)
      .environment(\.readerGlass, settings.glass && !reduceTransparency)
      .environment(\.readerMotion, !settings.reduceMotion && !reduceMotion)
      .tint(accent)
      .accentColor(accent)
      .preferredColorScheme(
        (playerOpen && settings.nightPlayer) || settings.theme == "dark"
          ? .dark : settings.theme == "light" ? .light : nil
      )
  }
}

struct ReaderBackdrop: View {
  @Environment(\.readerGlass) private var glass
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Color.paper.overlay {
      if glass {
        Image(scheme == .dark ? "TideNight" : "TideDay")
          .resizable().opacity(scheme == .dark ? 0.44 : 0.38)
          .overlay(Color.accentColor.opacity(0.025))
          .accessibilityHidden(true)
      }
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
  }
}

private struct ReaderSurface: ViewModifier {
  @Environment(\.readerGlass) private var glass
  let radius: CGFloat

  @ViewBuilder
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if glass {
      if #available(iOS 26.0, *) {
        content.glassEffect(.regular, in: shape)
      } else {
        content.background(.thinMaterial, in: shape)
          .overlay { shape.stroke(.white.opacity(0.34), lineWidth: 1) }
          .shadow(color: .black.opacity(0.06), radius: 7, y: 3)
      }
    } else {
      content.background(Color.card, in: shape)
        .overlay { shape.stroke(Color.rule.opacity(0.65), lineWidth: 0.6) }
    }
  }
}

extension View {
  func readerSurface(radius: CGFloat = 20) -> some View { modifier(ReaderSurface(radius: radius)) }
}
