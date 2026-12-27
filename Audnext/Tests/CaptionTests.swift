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

@Test func bookmarksUseCalibratedCueStartAndRejectOtherEditionsOrSelections() throws {
  let source = try authorizedBook(Edition())
  let layout = source.manifest.timeline
  let scope = CaptionScope(book: source.book.id, timeline: layout, singleAt: 67_000)
  let cues = Data("[00:00.500]海风\n[00:12.400]远方的灯光".utf8)
  var file = try CaptionParser.parse(cues, filename: "海岸.lrc", scope: scope)
  file.shift = 375
  let last = try #require(file.lines.last)
  let draft = try CaptionBookmark(last, document: file, book: source.book, range: 60_000...150_000)
  #expect(draft.draft.position == layout.position(at: 72_775))
  #expect(draft.draft.note == "远方的灯光" && draft.draft.original == nil)
  #expect(throws: ReaderError.self) { try CaptionBookmark(last, document: file, book: source.book, range: 0...60_000) }
  let other = try authorizedBook(Edition())
  #expect(throws: ReaderError.mediaChanged) {
    try CaptionBookmark(last, document: file, book: other.book, range: 0...150_000)
  }
  file.shift = -650
  let clipped = try CaptionBookmark(file.lines[0], document: file, book: source.book, range: 60_000...150_000)
  #expect(clipped.draft.position.bookMs == 60_000 && draft.draft.position.bookMs == 72_775)
  file.shift = -14_000
  #expect(throws: ReaderError.self) {
    try CaptionBookmark(file.lines[0], document: file, book: source.book, range: 60_000...150_000)
  }
}

@Test func filteredNotebookContainsOnlyVisibleRowsAndExplicitDrafts() async throws {
  let source = try authorizedBook(Edition())
  let point = source.manifest.timeline.position(at: 65_043)
  let note = Bookmark(
    bookmarkId: ReaderID(),
    itemId: source.book.id,
    revision: 1,
    position: point,
    note: "远方的灯光\r\n第二行 🌅",
    updatedAt: .now
  )
  let entry = IndexedNote(mark: note, title: "海岸\n一", chapter: "下集")
  let other = Bookmark(
    bookmarkId: ReaderID(),
    itemId: source.book.id,
    revision: 2,
    position: point,
    note: "未选择",
    updatedAt: .now
  )
  let excluded = IndexedNote(mark: other, title: "海岸一", chapter: "下集")
  let draft = PendingNote(id: ReaderID(), item: source.book.id, title: "海岸一", point: point, text: "待办远方", created: .now)
  let search = BookmarkSearch(
    text: "远方",
    book: source.book.id,
    byBook: true,
    pendingOnly: false,
    revision: 1,
    drafts: [draft.id]
  )
  let output = try await search.results([source.book.id: [entry, excluded]], pending: [draft])
  let text = String(decoding: try await output.notebook(includePending: false), as: UTF8.self)
  #expect(text.contains("《海岸 一》") && text.contains("下集 · 01:05.043"))
  #expect(text.contains("远方的灯光\n第二行 🌅") && !text.contains("未选择") && !text.contains("待办远方"))
  let all = String(decoding: try await output.notebook(includePending: true), as: UTF8.self)
  #expect(all.contains("待办远方") && all.contains("已保存 1 条 · 待同步 1 条"))
  for value in [note.id, note.itemId, draft.id, point.mediaVersionId, point.trackId] {
    #expect(!all.contains(value.description))
  }
  let empty = BookmarkSearch.Output(albums: [], pending: [draft], notes: [])
  await #expect(throws: ReaderError.self) { try await empty.notebook(includePending: false) }
}
