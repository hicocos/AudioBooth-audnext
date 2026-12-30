import SwiftUI

/// The background observes the finger directly. Static content above it does
/// not update on a drag. Only lines close to the lens need extra vertices.
struct GlassField: View {
  @Environment(\.glassPattern) private var pattern
  @Environment(\.glassTouch) private var touch
  @Environment(\.colorScheme) private var scheme
  @Environment(\.readerMotion) private var motion
  var preview = false

  var body: some View {
    GeometryReader { area in
      let frame = area.frame(in: .global)
      let point = touch?.point ?? .zero
      let center = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
      let pressed = motion && touch?.down == true && frame.insetBy(dx: -95, dy: -95).contains(point)
      let opacity = scheme == .dark ? 0.09 : 0.115
      ZStack {
        if pattern == .tide {
          Image(scheme == .dark ? "TideNight" : "TideDay").resizable()
            .opacity(preview ? 0.68 : (scheme == .dark ? 0.44 : 0.38))
        } else {
          RadialGradient(
            colors: [Color.forest.opacity(preview ? 0.16 : opacity), Color.forest.opacity(0.015), .clear],
            center: .topLeading,
            startRadius: 0,
            endRadius: max(100, area.size.width * 1.25)
          )
          FieldDrawing(
            pattern: pattern,
            tint: Color.forest.opacity(preview ? 0.3 : opacity),
            center: center,
            pressure: pressed ? 1 : 0,
            preview: preview
          )
          .animation(
            motion ? (pressed ? .easeOut(duration: 0.11) : .spring(duration: 0.45, bounce: 0.32)) : nil,
            value: pressed
          )
        }
      }
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

private struct FieldDrawing: View, Animatable {
  let pattern: GlassPattern
  let tint: Color
  let center: CGPoint
  nonisolated var pressure: CGFloat
  let preview: Bool

  nonisolated var animatableData: CGFloat {
    get { pressure }
    set { pressure = newValue }
  }

  var body: some View {
    let lens = TouchLens(center: center, radius: preview ? 76 : 99, strength: pressure)
    Canvas { context, size in
      guard size.width > 0 && size.height > 0 else { return }
      let grid = pattern == .grid
      let pitch: CGFloat = grid ? (preview ? 21 : 29) : (preview ? 16 : 22)
      let origin = pitch / 2
      var path = Path()
      if grid {
        for x in stride(from: origin, to: size.width, by: pitch) {
          line(&path, across: false, fixed: x, length: size.height, lens: lens)
        }
        for y in stride(from: origin, to: size.height, by: pitch) {
          line(&path, across: true, fixed: y, length: size.width, lens: lens)
        }
        context.stroke(path, with: .color(tint), lineWidth: preview ? 0.85 : 0.65)
      } else {
        for y in stride(from: origin, to: size.height, by: pitch) {
          for x in stride(from: origin, to: size.width, by: pitch) {
            let base = CGPoint(x: x, y: y)
            let point = lens.displace(base)
            let radius: CGFloat = (preview ? 1.55 : 1.4) * (1 + 0.65 * lens.weight(base))
            path.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
          }
        }
        context.fill(path, with: .color(tint))
      }
      if pressure > 0 {
        let gloss = Gradient(colors: [.white.opacity(0.27 * Double(pressure)), .clear])
        context.fill(
          Path(CGRect(origin: .zero, size: size)),
          with: .radialGradient(gloss, center: center, startRadius: 0, endRadius: lens.radius)
        )
      }
    }
  }

  private func line(_ path: inout Path, across: Bool, fixed: CGFloat, length: CGFloat, lens: TouchLens) {
    func point(_ variable: CGFloat) -> CGPoint {
      across ? CGPoint(x: variable, y: fixed) : CGPoint(x: fixed, y: variable)
    }
    let perpendicular = across ? center.y : center.x
    path.move(to: point(0))
    if pressure != 0, abs(fixed - perpendicular) < lens.radius {
      let parallel = across ? center.x : center.y
      let low = max(0, parallel - lens.radius)
      let high = min(length, parallel + lens.radius)
      if low < high {
        for v in stride(from: low, to: high, by: 7) { path.addLine(to: lens.displace(point(v))) }
        path.addLine(to: lens.displace(point(high)))
      }
    }
    path.addLine(to: point(length))
  }
}
