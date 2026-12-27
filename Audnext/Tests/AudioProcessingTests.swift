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
