import SwiftUI

/// Preserve the native slider and its accessibility actions. Its thumb
/// remains on the exact time coordinate while nearby ticks spread apart.
struct GlassScale: View {
  @Environment(\.readerMotion) private var motion
  @Environment(\.layoutDirection) private var layout
  let fraction: Double
  let editing: Bool
  var sample = false

  var body: some View {
    let amount = min(1, max(0, fraction))
    ScaleDrawing(
      fraction: layout == .rightToLeft ? 1 - amount : amount,
      pressure: editing && motion ? 1 : 0,
      sample: sample
    )
    .animation(motion ? .spring(duration: 0.26, bounce: editing ? 0 : 0.2) : nil, value: editing)
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

private struct ScaleDrawing: View, Animatable {
  let fraction: Double
  nonisolated var pressure: CGFloat
  let sample: Bool

  nonisolated var animatableData: CGFloat {
    get { pressure }
    set { pressure = newValue }
  }

  var body: some View {
    Canvas { context, size in
      let length = size.width - 32
      guard length > 0, size.height > 0 else { return }
      let track = 16 + length * CGFloat(fraction)
      let y = size.height / 2
      let lens = TouchLens(center: CGPoint(x: track, y: y), radius: 58, strength: pressure)
      let count = max(8, Int(length / (sample ? 6 : 5)))
      var past = Path()
      var next = Path()
      for i in 0...count {
        let original = CGPoint(x: 16 + CGFloat(i) / CGFloat(count) * length, y: y)
        let x = lens.displace(original).x
        let weight = lens.weight(original)
        let size: CGFloat = sample ? previewHeight(i) : (i.isMultiple(of: 5) ? 15 : 7)
        let height = max(3, size * (1 + weight * 0.9))
        let width: CGFloat = (sample ? 2.7 : 1.5) * (1 + weight * 0.45)
        let bar = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
        if x < track {
          past.addRoundedRect(in: bar, cornerSize: CGSize(width: width / 2, height: width / 2))
        } else {
          next.addRoundedRect(in: bar, cornerSize: CGSize(width: width / 2, height: width / 2))
        }
      }
      context.fill(past, with: .color(Color.forest.opacity(sample ? 0.84 : 0.56)))
      context.fill(next, with: .color(Color.muted.opacity(sample ? 0.48 : 0.26)))
    }
  }

  private func previewHeight(_ i: Int) -> CGFloat {
    let x = Double(i)
    let sample = 0.47 * sin(x * 0.31) + 0.29 * cos(x * 0.85) + 0.21 * sin(x * 1.72)
    return 6 + 30 * CGFloat(abs(sample))
  }
}

struct GlassPreview: View {
  @State private var amount = 0.38
  @State private var dragging = false

  var body: some View {
    VStack(spacing: 6) {
      Slider(value: $amount, in: 0...1) { dragging = $0 }
        .frame(height: 60)
        .background { GlassScale(fraction: amount, editing: dragging, sample: true) }
        .accessibilityLabel("玻璃效果预览")
    }
    .padding(.horizontal, 10).padding(.vertical, 12)
    .background { Color.paper.overlay { GlassField(preview: true) } }
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 16).stroke(Color.rule.opacity(0.7), lineWidth: 0.6) }
  }
}
