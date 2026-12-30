import SwiftUI

/// The playback engine never sends a UI event per audio buffer. Poll only
/// while the scene is visible and the user has enabled audio feedback.
struct SoundLightDriver: View {
  let reader: ReaderContext
  let enabled: Bool

  private struct Signal: Equatable {
    let enabled: Bool
    let output: CollectionMember?
  }

  var body: some View {
    let player = reader.player
    let active = enabled && player.state == .playing
    let signal = Signal(enabled: enabled, output: active ? player.current?.id : nil)
    Color.clear.frame(width: 0, height: 0)
      .onChange(of: enabled, initial: true) { _, value in player.output.setMetering(value) }
      .onDisappear {
        player.output.setMetering(false); reader.sound.reset()
      }
      .task(id: signal) {
        guard !Task.isCancelled else { return }
        reader.sound.reset()
        guard signal.output != nil else { return }
        while !Task.isCancelled {
          let sample = player.output.audioLevel
          reader.sound.read(sample)
          let quiet = sample == nil || ProcessInfo.processInfo.isLowPowerModeEnabled
          do { try await Task.sleep(for: .milliseconds(quiet ? 140 : 50)) } catch { return }
        }
      }
  }
}

struct SoundWave: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.soundLight) private var enabled
  @Environment(\.playerTint) private var tint
  var small = false

  var body: some View {
    let levels = enabled ? reader.sound.values : []
    Group {
      if levels.isEmpty {
        Image(systemName: "waveform")
      } else {
        Canvas { context, size in
          let pitch = size.width / CGFloat(levels.count)
          let width: CGFloat = pitch * 0.63
          var bars = Path()
          for (index, amplitude) in levels.enumerated() {
            let height = max(width, size.height * CGFloat(amplitude))
            let rect = CGRect(
              x: pitch * (CGFloat(index) + 0.5) - width / 2,
              y: (size.height - height) / 2,
              width: width,
              height: height
            )
            bars.addRoundedRect(in: rect, cornerSize: CGSize(width: width / 2, height: width / 2))
          }
          context.fill(bars, with: .color(tint))
        }
        .frame(width: small ? 23 : 30, height: small ? 14 : 20)
      }
    }
    .foregroundStyle(tint)
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

/// Keep the shadow and image out of the waveform's render loop.
struct SoundEdge: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.soundLight) private var enabled
  @Environment(\.playerTint) private var tint
  let radius: CGFloat
  var small = false

  var body: some View {
    if enabled {
      let strength = reader.sound.level
      let gradient = AngularGradient(
        colors: [tint, .white, tint, .white.opacity(0.8), tint],
        center: .center
      )
      RoundedRectangle(cornerRadius: radius, style: .continuous)
        .strokeBorder(gradient, lineWidth: (small ? 0.6 : 1.0) + CGFloat(strength) * (small ? 1.4 : 2.8))
        .opacity(0.15 + 0.8 * strength)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}
