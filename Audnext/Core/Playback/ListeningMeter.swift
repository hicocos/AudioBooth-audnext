import Foundation

/// Segment real listening at speed changes, buffering, seeks and pauses.
/// Media distance alone would double listening time at 2x, while wall time
/// alone would charge for network stalls. Only the shared portion counts.
struct ListeningMeter {
  struct Mark: Equatable {
    let action: PlaybackAction
    let bookMs: Int64
    let listenedMs: Int64?
    let heardRange: Range<Int64>?
  }

  private var start: Int64
  private var last: Int64
  private var elapsed: Double = 0
  private var clock: ContinuousClock.Instant
  private let speed: Double

  init(at ms: Int64, speed: Double, now: ContinuousClock.Instant = .now) {
    start = ms
    last = ms
    clock = now
    self.speed = max(0.25, speed)
  }

  mutating func sample(at ms: Int64, now: ContinuousClock.Instant = .now) -> [Mark] {
    let delta = clock.duration(to: now).components
    let wall = max(0, Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15)
    clock = now
    let movement = Double(ms - last)
    if movement < -200 || movement > wall * speed + 1500 {
      let marks = finish() + [Mark(action: .seek, bookMs: ms, listenedMs: nil, heardRange: nil)]
      last = ms
      start = ms
      return marks
    }
    guard movement > 0 else { return [] }
    last = ms
    elapsed += min(wall, movement / speed + 50)
    return elapsed >= 12_000 ? finish() : []
  }

  mutating func finish() -> [Mark] {
    guard last > start else { return [] }
    var marks: [Mark] = []
    let distance = last - start
    let heard = max(1, Int64(min(elapsed, Double(distance) / speed).rounded()))
    let parts = 1 + (heard - 1) / 120_000
    var from = start
    for index in 1...parts {
      let end = index == parts ? last : start + Int64(Double(distance) * Double(index) / Double(parts))
      let amount = heard / parts + (index <= heard % parts ? 1 : 0)
      marks.append(Mark(action: .listen, bookMs: end, listenedMs: amount, heardRange: from..<end))
      from = end
    }
    start = last
    elapsed = 0
    return marks
  }
}
