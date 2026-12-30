import AudnextDSP
import Foundation
import Testing

@testable import AudnextCore

@Test func allPresetsPreserveFrameCountAndLimitPeaks() throws {
  let dsp = try #require(an_dsp_create())
  defer { an_dsp_dispose(dsp) }
  #expect(!an_dsp_prepare(dsp, 0, 2, true))
  #expect(!an_dsp_prepare(dsp, 48000, 6, true))
  #expect(an_dsp_prepare(dsp, 48000, 2, true))
  for effect in SoundPreset.allCases {
    an_dsp_select(dsp, Int32(effect.rawValue), false)
    var values = (0..<(28_000 * 2)).map { i in Float(sin(Double(i * i % 197) * 0.15)) }
    let original = values
    values.append(9)
    values.withUnsafeMutableBytes { bytes in
      an_dsp_render(dsp, bytes.baseAddress, nil, 2, 28000, 0)
    }
    #expect(values.removeLast() == 9)
    if effect == .original { #expect(values == original) } else { #expect(values != original) }
    #expect(values.allSatisfy { $0.isFinite && abs($0) <= 1 })
  }
}

@Test func fastPaceRequiresContiguousSilenceOnBothChannels() throws {
  let dsp = try #require(an_dsp_create())
  defer { an_dsp_dispose(dsp) }
  #expect(an_dsp_prepare(dsp, 48000, 2, false))
  an_dsp_select(dsp, 0, true)
  var left = [Int16](repeating: 0, count: 4800)
  var right = left
  func feed(_ start: Int64) {
    left.withUnsafeMutableBytes { first in
      right.withUnsafeMutableBytes { second in
        an_dsp_render(dsp, first.baseAddress, second.baseAddress, 1, 4800, start)
      }
    }
  }
  for index in 0..<5 { feed(Int64(index * 100)) }
  #expect(!an_dsp_quiet(dsp, 499))
  feed(500)
  #expect(an_dsp_quiet(dsp, 520))
  #expect(!an_dsp_quiet(dsp, 620))
  right[4700] = 20000
  feed(600)
  #expect(!an_dsp_quiet(dsp, 670))
  #expect(right[4700] == 20000)
  right[4700] = 0
  for index in 7..<14 { feed(Int64(index * 100)) }
  #expect(an_dsp_quiet(dsp, 1300))
  an_dsp_reset(dsp)
  #expect(!an_dsp_quiet(dsp, 1300))
  feed(10000)
  #expect(!an_dsp_quiet(dsp, 10050))
  an_dsp_unprepare(dsp)
  #expect(!an_dsp_ready(dsp))
}

@Test func aSeekClearsEchoHistory() throws {
  let dsp = try #require(an_dsp_create())
  defer { an_dsp_dispose(dsp) }
  #expect(an_dsp_prepare(dsp, 44100, 1, true))
  an_dsp_select(dsp, Int32(SoundPreset.valley.rawValue), false)
  var impulse = [Float](repeating: 0, count: 2048)
  impulse[1000] = 1
  impulse.withUnsafeMutableBytes { an_dsp_render(dsp, $0.baseAddress, nil, 1, 2048, 0) }
  an_dsp_reset(dsp)
  var rest = [Float](repeating: 0, count: 20000)
  rest.withUnsafeMutableBytes { an_dsp_render(dsp, $0.baseAddress, nil, 1, 20000, 60000) }
  #expect(rest.allSatisfy { $0 == 0 })
}

@Test func meterReadsAudibleTimeKeepsDrySamplesAndRejectsOldLevelsAfterSeek() throws {
  let dsp = try #require(an_dsp_create())
  defer { an_dsp_dispose(dsp) }
  #expect(an_dsp_prepare(dsp, 48_000, 2, true))
  #expect(an_dsp_level(dsp, 0) < 0)
  an_dsp_metering(dsp, true)
  func feed(_ ms: Int64, _ value: Float) {
    let original = (0..<960).map { $0.isMultiple(of: 2) ? value : -value }
    var pcm = original
    pcm.withUnsafeMutableBytes { an_dsp_render(dsp, $0.baseAddress, nil, 2, 480, ms) }
    #expect(pcm == original)
  }
  for i in 0..<160 { feed(Int64(i * 10), i.isMultiple(of: 2) ? 0.06 : 0.4) }
  #expect(an_dsp_level(dsp, 0) < 0)
  #expect(abs(an_dsp_level(dsp, 1414) - 0.4) < 0.001)
  #expect(abs(an_dsp_level(dsp, 1427) - 0.06) < 0.001)
  #expect(an_dsp_level(dsp, 2000) < 0)
  an_dsp_reset(dsp)
  #expect(an_dsp_level(dsp, 1427) < 0)
  feed(670, 0)
  #expect(an_dsp_level(dsp, 670) == 0 && an_dsp_level(dsp, 1427) < 0)
  feed(730, 0.25)
  an_dsp_metering(dsp, false)
  #expect(an_dsp_level(dsp, 730) < 0)
  an_dsp_metering(dsp, true)
  #expect(an_dsp_level(dsp, 730) < 0)
  feed(840, 1.5)
  #expect(an_dsp_level(dsp, 730) < 0 && an_dsp_level(dsp, 840) == 1)
  an_dsp_unprepare(dsp)
  #expect(an_dsp_level(dsp, 840) < 0)
}

@Test func meterSupportsPlanarInt16AndHasNoEffectOnFastPace() throws {
  let dsp = try #require(an_dsp_create())
  defer { an_dsp_dispose(dsp) }
  #expect(an_dsp_prepare(dsp, 8000, 2, false))
  an_dsp_select(dsp, 0, true)
  an_dsp_metering(dsp, true)
  var left = [Int16](repeating: 0, count: 800)
  var right = [Int16](repeating: 16384, count: 800)
  func feed(_ time: Int64) {
    left.withUnsafeMutableBytes { a in
      right.withUnsafeMutableBytes { b in
        an_dsp_render(dsp, a.baseAddress, b.baseAddress, 1, 800, time)
      }
    }
  }
  feed(0)
  #expect(abs(an_dsp_level(dsp, 60) - 0.35355) < 0.001)
  #expect(!an_dsp_quiet(dsp, 30))
  #expect(right.allSatisfy { $0 == 16384 } && left.allSatisfy { $0 == 0 })
  right = left
  for i in 1...7 { feed(Int64(i * 100)) }
  #expect(an_dsp_level(dsp, 710) == 0 && an_dsp_quiet(dsp, 710))
}

@Test @MainActor func actualSoundTraceStaysFlatForSilenceAndResetsForUnavailableAudio() {
  let trace = SoundTrace()
  trace.read(nil)
  #expect(trace.values.isEmpty)
  for _ in 0..<100 { trace.read(0) }
  #expect(trace.values.count == 9 && trace.level == 0)
  trace.read(0.25)
  let speech = trace.level
  trace.read(0.8)
  let loud = trace.level
  trace.read(0)
  #expect(loud > speech && speech > 0 && loud <= 1)
  #expect(trace.level > 0 && trace.level < loud)
  for _ in 0..<100 { trace.read(0) }
  #expect(trace.values.allSatisfy { $0 == 0 })
  trace.read(.nan)
  #expect(trace.values.isEmpty)
  trace.read(0.1)
  trace.read(nil)
  #expect(trace.values.isEmpty && trace.level == 0)
}
