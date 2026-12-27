import SwiftUI

extension Color {
  static let paper = Color("Paper")
  static let forest = Color("Forest")
  static let onForest = Color("OnForest")
  static let ink = Color("Ink")
  static let muted = Color("Muted")
  static let mist = Color("Mist")
  static let foam = Color("Foam")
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
    padding(inset)
      .background(Color.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.rule.opacity(0.65), lineWidth: 0.6)
      }
  }

  func readerPage(_ title: String) -> some View {
    background(Color.paper.ignoresSafeArea())
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(Color.paper, for: .navigationBar)
  }
}
