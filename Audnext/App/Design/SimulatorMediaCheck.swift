#if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
import Foundation

/// Runs in the isolated simulator build only. Exercise the app's AVFoundation
/// adapter with local PCM silence, never with a reader's library or a network.
@MainActor
final class SimulatorMediaCheck {
  private let output: AudioPlayer
  private let directory = FileManager.default.temporaryDirectory
  private var failure: String?
  private var active: ReaderID?
  private var ended: ReaderID?
  private var processed = false
  private var latest: Int64 = 0
  private var step = "start"
  private var report: [String] = []

  init(covers: CoverStore) {
    output = AudioPlayer(covers: covers)
    output.event = { [weak self] id, event in
      guard let self else { return }
      switch event {
      case .playing: active = id
      case .time(let ms): if active == id { latest = ms }
      case .processing(.available): processed = true
      case .ended: ended = id
      case .failed(let error): failure = String(describing: error)
      default: break
      }
    }
    output.control = { [weak self] control in
      if case .audioUnavailable = control { self?.failure = "audio session unavailable" }
    }
  }

  func run() async {
    let result = directory.appendingPathComponent("audnext-media-check.txt")
    let url = directory.appendingPathComponent("test-silence.wav")
    defer {
      output.stop()
      try? FileManager.default.removeItem(at: url)
      try? report.joined(separator: "\n").write(to: result, atomically: true, encoding: .utf8)
    }
    do {
      try Self.silence().write(to: url)
      let first = ReaderID()
      output.setEffects(.clear, fast: false)
      try output.load(.file(url), at: 1_000, id: first)
      try output.play(rate: 1.0)
      try await wait("playing") { active == first && latest > 1_250 }
      try await wait("processing") { processed }
      output.pause()
      let paused = output.mediaMs ?? 0
      try await Task.sleep(for: .milliseconds(240))
      step = "pause"
      guard paused > 1_000, let still = output.mediaMs, abs(still - paused) < 80 else {
        throw ReaderError.unavailable
      }
      report.append("pause \(paused) ms")
      let second = ReaderID()
      step = "seek"
      guard output.seekInItem(to: 3_000, id: second) else { throw ReaderError.unavailable }
      output.limitPlayback(to: 4_500)
      let third = ReaderID()
      step = "stage"
      guard output.stage(.file(url), id: third) else { throw ReaderError.unavailable }
      try output.play(rate: 1.5)
      try await wait("seek and resume") { active == second && latest >= 3_000 }
      try await wait("ended") { ended == second }
      step = "boundary"
      guard let stop = output.mediaMs, abs(stop - 4_500) < 80 else { throw ReaderError.unavailable }
      report.append("boundary \(stop) ms")
      step = "advance"
      guard output.advance(to: third) else { throw ReaderError.unavailable }
      latest = 0
      try output.play(rate: 1)
      try await wait("staged track") { active == third && latest > 125 }
      report.append("PASS")
    } catch {
      report.append("FAIL \(step) \(failure ?? error.localizedDescription) at \(output.mediaMs ?? -1) ms")
    }
  }

  private func wait(_ label: String, until complete: () -> Bool) async throws {
    step = label
    for _ in 0..<200 {
      if failure != nil { throw ReaderError.unavailable }
      if complete() { report.append("\(label) \(latest) ms"); return }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw ReaderError.unavailable
  }

  private static func silence() -> Data {
    let count: UInt32 = 44_100 * 2 * 12
    var data = Data("RIFF".utf8)
    func append<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    append(count + 36)
    data.append(contentsOf: "WAVEfmt ".utf8)
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(UInt32(44_100))
    append(UInt32(88_200))
    append(UInt16(2))
    append(UInt16(16))
    data.append(contentsOf: "data".utf8)
    append(count)
    data.append(Data(count: Int(count)))
    return data
  }
}
#endif
