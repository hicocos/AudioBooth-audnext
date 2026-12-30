import Foundation
import Testing

@testable import AudnextCore

@Test func sharedBookRoundTripAndEditionCheck() throws {
  let edition = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let point = timeline.position(at: 75_500)
  let link = BookLink(origin: Fixture.origin, item: edition.item, point: point)
  let text = try #require(link.address?.absoluteString)
  #expect(text == "\(Fixture.origin.value)/app/#/reader/book/\(edition.item)?at_ms=75500&version=\(edition.version)")
  #expect(BookLink("海岸\n" + text)?.point(in: timeline) == point)
  #expect(
    BookLink(text.replacingOccurrences(of: edition.version.description, with: ReaderID().description))?.point(
      in: timeline
    ) == nil
  )
  for bad in [
    text + "&at_ms=45", text + "&key=x", text + "\n" + text,
    text.replacingOccurrences(of: "/app/", with: "/api/"),
    text.replacingOccurrences(of: "https://", with: "https://someone@"),
    text.replacingOccurrences(of: "https://", with: "http://"),
    text.replacingOccurrences(of: "75500", with: "-2"),
  ] {
    #expect(BookLink(bad) == nil)
  }
}

@Test func longSelectionsUseAcknowledgedRevision() async throws {
  struct Update: Decodable {
    let expectedRevision: Int64
    let baseEntries: [CollectionMember]
    let entries: [CollectionMember]
  }
  let id = ReaderID()
  let book = ReaderID()
  let members = (0..<407).map { _ in CollectionMember(book, track: ReaderID()) }
  let stub = Stub { request, count in
    #expect(request.httpMethod == "PUT")
    #expect(request.url?.path.hasSuffix(id.description) == true)
    let change: Update = try Wire.decode(from: #require(request.httpBody))
    #expect(change.expectedRevision == Int64(4 + count))
    #expect(change.baseEntries.isEmpty)
    #expect(change.entries == (count == 1 ? Array(members.prefix(384)) : Array(members.suffix(23))))
    return Response(
      200,
      data: Data(
        """
        {"collection_id":"\(id)","revision":\(5 + count)}
        """.utf8
      )
    )
  }
  let api = try Fixture.client(stub)
  let list = BookCollection(collectionId: id, revision: 5, name: "通勤", items: [])
  let count = try await api.appendToCollection(list, title: list.title, tracks: true, members: members + members)
  #expect(count == 407)
  let sent = await stub.all()
  #expect(sent.count == 2)
  #expect(
    sent.first?.value(forHTTPHeaderField: "Idempotency-Key") != sent.last?.value(forHTTPHeaderField: "Idempotency-Key")
  )
}

@Test func favoritePlaybackContinuesThroughInvalidPage() async throws {
  let edition = Edition()
  let stub = Stub { request, count in
    let first = count == 1
    #expect(request.url?.query?.contains("item_id=\(edition.item)") == true)
    #expect(request.url?.query?.contains("cursor=second") == !first)
    let track = first ? edition.first : edition.second
    let body = """
      {"items":[{"item":{"item_id":"\(edition.item)","title":"海岸","availability":"available","media_version_id":"\(edition.version)"},
      "media_version_id":"\(edition.version)","playable":\(!first),
      "track":{"track_id":"\(track)","ordinal":\(count),"offset_ms":\(first ? 0 : 60000),"duration_ms":\(first ? 60000 : 90000)}}],
      "next_cursor":\(first ? "\"second\"" : "null")}
      """
    return Response(200, data: Data(body.utf8))
  }
  let api = try Fixture.client(stub)
  let start = try await api.favoriteStart(album: edition.item, visible: nil)
  #expect(start.earlier.isEmpty && start.following.isEmpty)
  #expect(start.current.selection?.track.id == edition.second)
}

@Test func largeBookmarkIndexPreservesOrderingAndCancelsObsoleteSearches() async throws {
  let now = Date()
  let book = Edition()
  let layout: Timeline = try Wire.decode(from: Data(book.layout.utf8))
  var notes: [ReaderID: [IndexedNote]] = [:]
  let first = ReaderID()
  for index in 0..<250 {
    let id = index == 0 ? first : ReaderID()
    var rows: [IndexedNote] = []
    for number in 0..<40 {
      let mark = Bookmark(
        bookmarkId: ReaderID(),
        itemId: id,
        revision: 1,
        position: layout.position(at: Int64((39 - number) * 1_000)),
        note: number == 7 ? "这里有灯塔" : "普通笔记",
        updatedAt: now.addingTimeInterval(-Double(index * 40 + number))
      )
      rows.append(IndexedNote(mark: mark, title: "海岸 \(index+1)", chapter: "篇章 \(number)"))
    }
    notes[id] = rows
  }
  let unfinished = PendingNote(
    id: ReaderID(),
    item: first,
    title: "海岸 1",
    point: layout.position(at: 9_000),
    text: "灯塔草稿",
    created: now,
    chapter: "起航"
  )
  func query(_ word: String = "", album: ReaderID? = nil, byBook: Bool = false, drafts: Bool = false) -> BookmarkSearch
  {
    BookmarkSearch(text: word, book: album, byBook: byBook, pendingOnly: drafts, revision: 1, drafts: [unfinished.id])
  }
  let initial = try await query().results(notes, pending: [unfinished])
  #expect(initial.albums.count == 250 && initial.notes.count == 10_000)
  #expect(initial.notes.first?.mark.updatedAt == now && initial.pending == [unfinished])
  let byBook = try await query(byBook: true).results(notes, pending: [unfinished])
  #expect(byBook.notes.first?.mark.position.bookMs == 0)
  #expect(byBook.notes[40].title == "海岸 2" && byBook.notes[360].title == "海岸 10")
  let captured = notes
  let old = Task { try await query("普通").results(captured, pending: [unfinished]) }
  old.cancel()
  await #expect(throws: CancellationError.self) { try await old.value }
  let filtered = try await query("灯塔").results(notes, pending: [unfinished])
  #expect(filtered.notes.count == 250 && filtered.pending.count == 1)
  let single = try await query("篇章 27", album: first).results(notes, pending: [unfinished])
  #expect(single.notes.count == 1 && single.pending.isEmpty)
  let drafts = try await query("起航", drafts: true).results(notes, pending: [unfinished])
  #expect(drafts.notes.isEmpty && drafts.pending == [unfinished])
}

@Test func calendarSearchKeepsDailyTotalsAndCancelsOldQueries() async throws {
  let now = Date(timeIntervalSince1970: 1_811_297_600)
  let rows = (0..<40).map { i in
    DayReading(
      item: ReaderID(),
      title: "书名 \(i)",
      cover: nil,
      position: Position(mediaVersionId: ReaderID(), trackId: ReaderID(), trackMs: 1200, bookMs: 1200),
      chapter: i == 11 ? "归航" : "开场",
      heard: 1500,
      date: now
    )
  }
  let days = Dictionary(
    uniqueKeysWithValues: (0..<250).map { offset in
      (ListeningJournal.key(now.addingTimeInterval(Double(-offset * 86_400))), rows)
    }
  )
  let today = ListeningJournal.key(now)
  let all = try await JournalSearch(text: "", revision: 12).results(days)
  #expect(all.dates.count == 250 && all.dates.first == today)
  #expect(all.groups[today]?.count == 40 && all.amounts[today] == 60_000)
  let filtered = try await JournalSearch(text: "  归航  ", revision: 12).results(days)
  #expect(filtered.amounts == all.amounts && filtered.dates(for: today) == [today])
  #expect(filtered.groups[today]?.map(\.id) == [rows[11].id])
  let none = try await JournalSearch(text: "无结果", revision: 12).results(days)
  #expect(none.dates(for: today).isEmpty && none.dates(for: nil).isEmpty && none.amounts == all.amounts)
  let previous = Task { try await JournalSearch(text: "书名", revision: 12).results(days) }
  previous.cancel()
  await #expect(throws: CancellationError.self) { try await previous.value }
}

@Test func recentHistoryHidesOnlyOneConfirmedRevision() async throws {
  let book = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(book.layout.utf8))
  let stub = Stub { request, _ in
    #expect(request.httpMethod == "DELETE")
    #expect(request.url?.path == "/api/v1/me/recent/\(book.item)" && request.httpBody == nil)
    #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
    let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(Set(query.map { "\($0.name)=\($0.value ?? "")" }) == ["shelf=in_progress", "revision=44"])
    return Response(204)
  }
  let api = try Fixture.client(stub)
  for revision: Int64 in [-1, 44] {
    let value = ContinuingBook(
      itemId: book.item,
      title: "海岸",
      position: timeline.position(at: 3_000),
      revision: revision,
      preview: nil
    )
    if revision < 0 {
      await #expect(throws: ReaderError.invalidResponse) { try await api.hideRecent(value) }
    } else {
      try await api.hideRecent(value)
    }
  }
  #expect(await stub.all().count == 1)
  let now = Date()
  let before = DayReading(
    item: book.item,
    title: "海岸",
    cover: nil,
    position: timeline.position(at: 1_510),
    chapter: "起点",
    heard: 500,
    date: now
  )
  var after = before
  after.date = now.addingTimeInterval(86_400)
  after.position = timeline.position(at: 65_900)
  after.chapter = "下集"
  let days = ["2026-11-01": [before], "2026-11-02": [after]]
  let visible = try await ListeningJournal.latest(days, query: "下集")
  #expect(visible.count == 1 && visible.first?.position == after.position)
  #expect(try await ListeningJournal.latest(days, query: "起点").isEmpty)
  #expect(try await ListeningJournal.latest(days, query: "").count == 1)
}
