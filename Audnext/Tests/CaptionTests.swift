import Foundation
import Testing

@testable import AudnextCore

@Test func timedCuesAreNormalizedAndClippedToTheSelectedVersion() async throws {
  let edition = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let scope = CaptionScope(book: edition.item, timeline: timeline, singleAt: 75000)
  let data = Data(
    """
    WEBVTT

    NOTE example
    00:02.125 --> 00:04.125
    ignore me

    00:00:00,250 --> 00:00:02,000 align:start
    <i>起点</i>

    00:00.250 --> 00:01.300
    &lt;测试&gt;

    00:01.500 --> 00:03.0
    第二行

    01:29.000 --> 01:40.000
    末尾
    """.utf8
  )
  var value = try CaptionParser.parse(data, filename: "海岸.vtt", scope: scope)
  #expect(value.lines.count == 3)
  #expect(value.lines.first == CaptionLine(start: 60250, end: 61500, text: "起点\n<测试>"))
  #expect(value.lines.last?.end == 150000)
  #expect(value.active(at: 60249) == nil)
  #expect(value.active(at: 61500) == 1)
  #expect(value.active(at: 63000) == nil)
  value.shift = -1500
  #expect(value.start(value.lines[0]) == 60000)
  #expect(value.active(at: 60000) == 1)
  #expect(value.allows(-90000) == false)
  let files = try deviceFiles(Fixture.client(Stub { _, _ in throw ReaderError.network }))
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let store = CaptionLibrary(files: files)
  try await store.save(value)
  #expect(try await store.read(scope)?.shift == -1500)
  let other = CaptionScope(book: edition.item, timeline: timeline, singleAt: nil)
  #expect(try await store.read(other) == nil)
  try await store.removeAll()
  #expect(try await store.read(scope) == nil)
}

@Test func textWithMultipleTimestampsAndMalformedFiles() throws {
  let edition = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let scope = CaptionScope(book: edition.item, timeline: timeline, singleAt: nil)
  let text = "[offset:100]\r\n[00:00.25][00:02.500]第一段\r\n[00:01.300]第二段"
  let parsed = try CaptionParser.parse(Data(text.utf8), filename: "字幕.lrc", scope: scope)
  #expect(parsed.lines.map(\.start) == [150, 1200, 2400])
  #expect(parsed.lines.map(\.end) == [1200, 2400, 150000])
  #expect(CaptionParser.timestamp("00:60.000") == nil)
  #expect(CaptionParser.timestamp("1:00:05,75") == 3_605_750)
  #expect(CaptionParser.timestamp("00:01.5000") == nil)
  for bad in ["", "没有时间戳", "00:04 --> 00:03\n倒序", "[08:13.150]范围以外"] {
    #expect(throws: ReaderError.self) { try CaptionParser.parse(Data(bad.utf8), filename: "字幕", scope: scope) }
  }
}

@Test func longFormTimestampsWordTimingAndMissingSRTSeparators() throws {
  let track = Track(trackId: ReaderID(), ordinal: 1, offsetMs: 0, durationMs: 7_200_000, label: "长音轨")
  let timeline = try Timeline(mediaVersionId: ReaderID(), durationMs: track.durationMs, tracks: [track])
  let scope = CaptionScope(book: ReaderID(), timeline: timeline, singleAt: nil)
  let data = Data("[01:01:02.300]<61:02.30>这一句<61:02.65>分两段\n[61:04:55]下一句".utf8)
  let lrc = try CaptionParser.parse(data, filename: "test.lrc", scope: scope)
  #expect(lrc.lines.map(\.start) == [3_662_300, 3_664_550])
  #expect(lrc.lines.first?.text == "这一句分两段")
  let srt = Data(
    """
    1
    00:00:02,000 --> 00:00:04,000
    第一行
    2
    00:00:08,000 --> 00:00:12,000
    第二行
    """.utf8
  )
  var captions = try CaptionParser.parse(srt, filename: "test.srt", scope: scope)
  #expect(captions.lines.map(\.text) == ["第一行", "第二行"])
  #expect(captions.location(at: 100)?.nearby == 0)
  #expect(captions.location(at: 4_800)?.nearby == 0)
  #expect(captions.location(at: 7_000)?.nearby == 1)
  #expect(captions.active(at: 7_000) == nil)
  captions.shift = -2_000
  #expect(captions.active(at: 7_000) == 1)
  #expect(captions.location(at: 19_000)?.nearby == 1)
}
