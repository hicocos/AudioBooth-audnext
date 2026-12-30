import Foundation
import Observation

/// A half-second of visual history, never audio samples. Silence remains
/// flat. Missing or unsupported audio produces no simulated movement.
@MainActor @Observable
final class SoundTrace {
  private(set) var values: [Double] = []
  var level: Double { values.last ?? 0 }

  func read(_ rms: Float?) {
    guard let rms, rms.isFinite, rms >= 0 else { reset(); return }
    let decibels = 20 * log10(max(0.0001, Double(rms)))
    let target = min(1, max(0, (decibels + 52) / 48))
    let start = level
    let next = start + (target - start) * (target > start ? 0.78 : 0.32)
    let amplitude = next < 0.01 ? 0 : next
    if values.count == 9, values.allSatisfy({ $0 == amplitude }) { return }
    if values.isEmpty { values = Array(repeating: 0, count: 9) }
    values.removeFirst()
    values.append(amplitude)
  }

  func reset() {
    if !values.isEmpty { values.removeAll(keepingCapacity: true) }
  }
}
