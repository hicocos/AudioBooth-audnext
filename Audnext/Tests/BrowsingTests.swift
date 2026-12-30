import Foundation
import Testing

@testable import AudnextCore

private func samples(_ count: Int) -> [BookSummary] {
  (0..<count).map { i in
    BookSummary(
      itemId: ReaderID(),
      title: "海岸 \(i)",
      availability: "available",
      mediaVersionId: ReaderID(),
      durationMs: 60000,
      cover: nil,
      card: .init(
        authors: ["作者"],
        narrators: [],
        hasAudio: true,
        favorite: true,
        completed: false,
        progressMs: 1500,
        seriesVolume: nil
      ),
      authors: nil
    )
  }
}

@Test @MainActor func catalogReturnAndInvalidAnchors() async throws {
  let list = samples(3)
  let store = CatalogPages<String, BookSummary>()
  var calls = 0
  func fetch(_ cursor: String?, _ count: Bool) async throws -> Page<BookSummary> {
    calls += 1
    if count { throw ReaderError.server(400, "INVALID_QUERY") }
    if cursor == nil { return Page(items: [list[0], list[0]], nextCursor: "second") }
    if cursor == "second" { return Page(items: [list[1]], nextCursor: "third") }
    throw ReaderError.server(400, "STALE_CURSOR")
  }
  await store.load("first", fetch: fetch)
  #expect(store.items.count == 1 && store.number == 1 && store.canGoForward && !store.canGoBack)
  await store.load("first", move: .forward, fetch: fetch)
  await store.load("first", fetch: fetch)
  #expect(calls == 3 && store.number == 2 && store.canGoBack)
  await store.load("first", move: .forward, fetch: fetch)
  #expect(calls == 5 && store.number == 1 && store.items.first?.id == list[0].id)
  await store.load("first", move: .forward, fetch: fetch)
  await store.load("first", move: .back, fetch: fetch)
  #expect(store.number == 1 && calls == 7)
  await store.load(
    "new",
    fetch: { cursor, _ in
      #expect(cursor == nil)
      return Page(items: [list[2]], nextCursor: "another", currentPage: 1, totalPages: 12)
    }
  )
  #expect(store.total == 12)
  await store.load("new", move: .forward) { _, _ in throw ReaderError.network }
  #expect(store.problem != nil && store.number == 1 && store.canGoForward)
  await store.load("new", move: .retry) { cursor, _ in
    #expect(cursor == "another")
    return Page(items: [list[1]], nextCursor: "another")
  }
  #expect(store.number == 2 && !store.canGoForward)
}

@Test @MainActor func slowPageCannotReplaceNewSearch() async {
  let books = samples(2)
  let store = CatalogPages<String, BookSummary>()
  await store.load("old") { _, _ in
    await store.load("new") { _, _ in Page(items: [books[1]], nextCursor: nil) }
    return Page(items: [books[0]], nextCursor: "unexpected")
  }
  #expect(store.query == "new" && store.items.first?.id == books[1].id && !store.canGoForward)
}

@Test func stableDailyRecommendations() throws {
  let books = samples(58)
  var deck = RecommendationDeck(scope: "this", library: nil)
  deck.step()
  #expect(deck.featured == nil)
  deck.append(Page(items: Array(books.prefix(30)), nextCursor: "page"))
  let first = try #require(deck.featured)
  let rail = deck.rail.map(\.id)
  #expect(rail.count == 12 && !rail.contains(first.id))
  for _ in 0..<55 { deck.step() }
  let shown = deck.featured?.id
  deck.append(Page(items: Array(books.suffix(30)), nextCursor: "page"))
  #expect(deck.featured?.id == shown && deck.rail.map(\.id) == rail)
  #expect(deck.cards.count == 46 && deck.cursor == nil)
  var again = RecommendationDeck(scope: "this", library: nil)
  again.append(Page(items: Array(books.prefix(30)), nextCursor: nil))
  #expect(again.featured?.id == first.id)
}

@Test func previewsAreScopedAndCannotGrantPlayback() async throws {
  let identity = ReaderIdentity(origin: Fixture.origin, userId: Fixture.user, deviceId: Fixture.device)
  let other = ReaderIdentity(origin: Fixture.origin, userId: ReaderID(), deviceId: Fixture.device)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(ReaderID().description)
  defer { try? FileManager.default.removeItem(at: root) }
  let key = ReaderID()
  let books = samples(15)
  let home = LibraryHome(
    counts: .init(readableItems: 5000, completedItems: 2, inProgressItems: 4),
    recentlyAdded: books,
    continueSeries: books
  )
  let disk = LibraryCache(identity: identity, root: root)
  await disk.store(HomePreview(home, library: key))
  let reopened = LibraryCache(identity: identity, root: root)
  let snapshot = await reopened.preview(key)
  #expect(snapshot?.display.recentlyAdded.count == 12)
  #expect(snapshot?.display.continueSeries.isEmpty == true)
  #expect(snapshot?.display.recentlyAdded.allSatisfy { $0.card == nil && $0.availability == "preview" } == true)
  #expect(await reopened.preview(nil) == nil)
  let separate = LibraryCache(identity: other, root: root)
  #expect(await separate.preview(key) == nil)
  let cover = try #require(Cover(path: "/api/v1/media/\(ReaderID())/covers/\(ReaderID())"))
  await reopened.store(Data([10, 20]), for: cover, size: 360)
  #expect(await reopened.cover(cover, size: 120) == Data([10, 20]))
  #expect(await reopened.cover(cover, size: 480) == nil)
  await reopened.store(HomePreview(home, library: key, now: Date().addingTimeInterval(-43_201)))
  #expect(await reopened.preview(key) == nil)
  await reopened.clear(closing: true)
  await reopened.store(HomePreview(home, library: nil))
  #expect(await reopened.preview(nil) == nil)
}

@Test @MainActor func clockAndIndexedBookmarksSurviveReopen() async throws {
  let files = try deviceFiles(Fixture.client(Stub { _, _ in throw ReaderError.network }))
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let edition = Edition()
  let book: BookDetail = try Wire.decode(from: edition.detail)
  let layout = try book.checkedTimeline()
  let journal = ListeningJournal(files: files)
  let key = ListeningJournal.key(Date())
  journal.record(.seek, book: book, point: layout.position(at: 50100), heard: 50000)
  #expect(journal.days.isEmpty)
  journal.record(.listen, book: book, point: layout.position(at: 51100), heard: 1000)
  let point = layout.position(at: 67000)
  journal.record(.seek, book: book, point: point, heard: 15000)
  let mark = Bookmark(
    bookmarkId: ReaderID(),
    itemId: book.id,
    revision: 5,
    position: point,
    note: "想重听",
    updatedAt: Date()
  )
  journal.index([mark], item: book.id, title: book.title, timeline: layout, complete: true)
  let restored = ListeningJournal(files: files)
  await restored.prepare()
  #expect(restored.days[key]?.first?.heard == 1000 && restored.days[key]?.first?.position == point)
  #expect(restored.notes[book.id]?.first?.mark.note == "想重听")
  #expect(restored.notes[book.id]?.first?.chapter == "下集")
  try restored.remove(day: key)
  restored.removeMark(mark)
  #expect(restored.days.isEmpty && restored.notes[book.id]?.isEmpty == true)
}

@Test func reportAnchorsMonthDayLabelsAcrossNewYear() throws {
  let samples = ["12/29", "12/30", "12/31", "01/01", "01/02", "01/03", "01/04"].enumerated().map { i, label in
    ListeningReport.Sample(label: label, listenedMs: Int64((i + 1) * 1000))
  }
  let report = ListeningReport(
    days: 7,
    timeZone: "Asia/Shanghai",
    startDate: "2026-12-29",
    previous: .init(listenedMs: 0, books: 0),
    totals: .init(listenedMs: 28000, books: 1),
    series: samples,
    top: []
  )
  let values = try report.byDate()
  #expect(values.count == 7)
  #expect(values["2026-12-31"] == 3000 && values["2027-01-01"] == 4000)
}

@Test @MainActor func permissionDenialInvalidatesDelayedHomeAndCachedCards() async throws {
  let stub = Stub { request, _ in
    if request.url?.path.hasSuffix("/continue") == true { return Response(403) }
    try? await Task.sleep(for: .milliseconds(60))
    return Response(
      200,
      data: Data(
        """
        {"counts":{"readable_items":100,"completed_items":1,"in_progress_items":4},
         "recently_added":[],"continue_series":[]}
        """.utf8
      )
    )
  }
  let identity = ReaderID()
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let api = try ReaderAPI(
    site: site,
    tokens: Credentials(Fixture.auth(user: identity), origin: Fixture.origin),
    remember: false
  )
  let library = ReaderLibrary(
    api: api,
    rules: try Wire.decode(
      from: Data(
        """
        {"name":"测试","setup_required":false,"maintenance":false,"web_playback":true}
        """.utf8
      )
    ),
    settings: ReaderSettings(scope: identity.description)
  )
  let preview = LibraryHome(
    counts: .init(readableItems: 45, completedItems: 1, inProgressItems: 4),
    recentlyAdded: samples(3),
    continueSeries: []
  )
  await library.cache.store(HomePreview(preview, library: nil))
  await library.reloadHome()
  #expect(library.home == nil && !library.isPreview && library.homeError != nil)
  #expect(await library.cache.preview(nil) == nil)
  await library.close()
}

@Test @MainActor func pendingChapterIsLocalOnlyAndLegacyDraftStillDecodes() async throws {
  let edition = Edition()
  let book: BookDetail = try Wire.decode(from: edition.detail)
  let point = try book.checkedTimeline().position(at: 66000)
  let stub = Stub { request, _ in
    let data = try #require(request.httpBody)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["chapter"] == nil)
    let response = Bookmark(
      bookmarkId: ReaderID(),
      itemId: edition.item,
      revision: 1,
      position: point,
      note: "记下来",
      updatedAt: Date()
    )
    return Response(201, data: try Wire.encode(response))
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let downloads = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  downloads.connectivity(false, permitsDownloads: true)
  let outbox = try BookmarkOutbox(api: api, files: files, downloads: downloads)
  let sent = try await outbox.create(book: book, point: point, note: "记下来")
  #expect(!sent)
  let restarted = try BookmarkOutbox(api: api, files: files, downloads: downloads)
  let draft = try #require(restarted.pending.first)
  #expect(draft.chapter == "下集")
  let old = PendingNote(
    id: draft.id,
    item: draft.item,
    title: draft.title,
    point: point,
    text: draft.text,
    created: draft.created
  )
  let legacy: PendingNote = try Wire.decode(from: Wire.encode(old))
  #expect(legacy.chapter == nil)
  let journal = ListeningJournal(files: files)
  restarted.journal = journal
  downloads.connectivity(true, permitsDownloads: true)
  await restarted.retry(draft)
  #expect(restarted.pending.isEmpty && journal.notes[book.id]?.first?.chapter == "下集")
  let saved = try #require(journal.notes[book.id]?.first?.mark)
  let older = Bookmark(
    bookmarkId: saved.id,
    itemId: book.id,
    revision: 0,
    position: point,
    note: "旧的",
    updatedAt: Date()
  )
  journal.index([older], item: book.id, title: book.title, timeline: nil, complete: true)
  #expect(journal.notes[book.id]?.first?.mark.note == "记下来")
  journal.index([], item: book.id, title: book.title, timeline: nil, complete: true)
  #expect(journal.notes[book.id]?.isEmpty == true)
}

@Test func albumIntroductionKeepsParagraphsAndInlineCode() {
  let html = "<p>海风 &amp; &#x6D77;浪</p><p>灯塔<br/>月光 &#8230;</p><img src='https://example.invalid/a'>"
  #expect(BookDetail.cleanIntroduction(html) == "海风 & 海浪\n灯塔\n月光 …")
  let code = "\u{60}name\u{60} 和 \u{60}n\u{60} 不换行"
  #expect(BookDetail.cleanIntroduction(code + "\u{60}n\u{60}n新段") == code + "\n\n新段")
  #expect(BookDetail.cleanIntroduction("路径 C:\\novel\\new\\n结束") == "路径 C:\\novel\\new\n结束")
  #expect(BookDetail.cleanIntroduction("数值 1 < 2 > 0 &lt;标题&gt; &copy;") == "数值 1 < 2 > 0 <标题> &copy;")
  #expect(BookDetail.cleanIntroduction("<style>.a {}</style><script>bad()</script><br>") == nil)
}

@Test func searchLongDirectoriesAndSkipAlreadyIncludedTracks() async throws {
  let tracks = (0..<5_024).map { index in
    Track(
      trackId: ReaderID(),
      ordinal: index + 1,
      offsetMs: Int64(index) * 1_000,
      durationMs: 1_000,
      label: index == 2999 ? "夜间的风" : nil
    )
  }
  let timeline = try Timeline(mediaVersionId: ReaderID(), durationMs: Int64(tracks.count) * 1_000, tracks: tracks)
  #expect(timeline.chapterGroups.count <= 24)
  #expect(timeline.chapterGroups.flatMap(Array.init) == Array(tracks.indices))
  #expect(timeline.matchingChapters("１，第 ５ 至 ７ 集、8～9, 6") == [0, 4, 5, 6, 7, 8])
  #expect(timeline.matchingChapters("第3－5章", reversed: true) == [4, 3, 2])
  #expect(timeline.matchingChapters("5024") == [5023])
  for invalid in ["0", "5—3", "1,2-", "1—6000", "1--2", "1,,3"] {
    #expect(timeline.matchingChapters(invalid).isEmpty)
  }
  let results = try await ChapterSearch(term: "夜间", reversed: true).results(in: timeline)
  #expect(results == [2999])
  let omitted = tracks[2].id
  let matches = try await TrackResults.matching("2-4", in: timeline, excluding: [omitted])
  #expect(matches.tracks.map(\.ordinal) == [2, 3, 4])
  #expect(matches.ids == Set([tracks[1].id, tracks[3].id]))
}

@Test func dailyGoalsOnlyCountTheCurrentWindow() throws {
  let calendar = Calendar(identifier: .gregorian)
  let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 13)))
  let amounts: [String: Int64] = [
    "2025-12-04": 45_000_000, "2025-12-05": 900_000, "2025-12-31": 120_000,
    "2026-01-01": -1, "2026-01-02": 1_234_000, "2026-01-03": 600_000, "2026-01-04": 40_000_000,
  ]
  let active = ListeningPeriod(amounts: amounts, minutes: 15, ending: now)
  #expect(active.dates.count == 30 && active.today == 600_000)
  #expect(active.activeDays == 4 && active.targetDays == 2)
  #expect(active.maximum == 1_234_000 && active.total == 2_854_000)
  #expect(ListeningPeriod(amounts: amounts, minutes: 0, ending: now).targetDays == 0)
  #expect(ListeningJournal.sum(.max - 1, 10) == Int64.max)
}

@Test @MainActor func confirmedSearchesAreScopedAndExcludeLinks() throws {
  let suite = ReaderID().description
  let storage = try #require(UserDefaults(suiteName: suite))
  defer { storage.removePersistentDomain(forName: suite) }
  let settings = ReaderSettings(scope: "profile", store: storage)
  let library = ReaderID()
  for i in 1...20 { settings.remember(LibrarySearch("词条 \(i)", in: library)) }
  let saved = settings.recentSearches(in: library)
  #expect(saved.count == 12 && saved.first == "词条 20" && saved.last == "词条 9")
  for text in [
    "https://reader.example.org/app/item?q=test", "www.example.org", "  ", "多\n行", String(repeating: "词", count: 129),
  ] {
    #expect(LibrarySearch(text, in: nil) == nil)
  }
  settings.remember(LibrarySearch("  Story  ", in: nil))
  settings.remember(LibrarySearch("story", in: nil))
  settings.remember(LibrarySearch("词条 20", in: library, local: true))
  settings.remember(LibrarySearch("仅本机", in: library, local: true))
  settings.remember(LibrarySearch("离线", in: nil, local: true))
  let reopened = ReaderSettings(scope: "profile", store: storage)
  #expect(reopened.recentSearches(in: nil) == ["story"])
  #expect(reopened.recentSearches(in: nil, local: true) == ["离线"])
  #expect(reopened.recentSearches(in: library) == saved)
  #expect(ReaderSettings(scope: "second", store: storage).recentSearches(in: library).isEmpty)
  reopened.removeSearch("词条 20", in: library)
  #expect(reopened.recentSearches(in: library, local: true) == ["仅本机", "词条 20"])
  reopened.removeSearch(in: library, local: true)
  #expect(reopened.recentSearches(in: library, local: true).isEmpty)
  #expect(reopened.recentSearches(in: library).first == "词条 19")
  reopened.rememberSearches = false
  reopened.remember(LibrarySearch("关闭后", in: nil))
  reopened.remember(LibrarySearch("关闭后", in: nil, local: true))
  let cold = ReaderSettings(scope: "profile", store: storage)
  #expect(cold.recentSearches(in: library).isEmpty && cold.recentSearches(in: nil).isEmpty)
  #expect(cold.recentSearches(in: nil, local: true).isEmpty)
}

@Test @MainActor func aLateLibraryResponseCannotReplaceTheNewConnectionOrClearTheSelection() async throws {
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let libraryId = ReaderID()
  let stub = Stub { request, count in
    #expect(request.url?.path == "/api/v1/libraries")
    if count == 1 {
      for await _ in gate.stream { break }
      return Response(200, data: Data(#"{"items":[]}"#.utf8))
    }
    return Response(
      200,
      data: Data(
        """
        {"items":[{"library_id":"\(libraryId)","name":"在听书库","availability":"online"}]}
        """.utf8
      )
    )
  }
  let identity = ReaderID()
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let api = try ReaderAPI(
    site: site,
    tokens: Credentials(Fixture.auth(user: identity), origin: Fixture.origin),
    remember: false
  )
  let scope = "test.\(identity)"
  let defaults = try #require(UserDefaults(suiteName: scope))
  defer { defaults.removePersistentDomain(forName: scope) }
  let library = ReaderLibrary(
    api: api,
    rules: try Wire.decode(
      from: Data(#"{"name":"测试","setup_required":false,"maintenance":false,"web_playback":true}"#.utf8)
    ),
    settings: ReaderSettings(scope: scope, store: defaults)
  )
  library.selectedLibrary = libraryId
  let pending = Task { await library.reloadLibraries() }
  for _ in 0..<400 {
    if await !stub.all().isEmpty { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  library.suspendRemoteReads()
  await library.reloadLibraries()
  gate.continuation.finish()
  await pending.value
  #expect(library.libraryName == "在听书库" && library.selectedLibrary == libraryId && library.libraries.count == 1)
  library.selectedLibrary = nil
  #expect(library.libraryName == "在听书库" && library.selectedLibrary == nil && !library.canSwitchLibrary)
  #expect(library.librariesError == nil)
  await library.close()
}

@Test @MainActor func localMidnightSplitsElapsedTimeAndKeepsTheBookClockAtDoubleSpeed() async throws {
  let files = try deviceFiles(Fixture.client(Stub { _, _ in throw ReaderError.network }))
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let source = try authorizedBook(Edition())
  let book = source.book
  let layout = source.manifest.timeline
  let journal = ListeningJournal(files: files)
  let calendar = Calendar(identifier: .gregorian)
  let end = try #require(
    calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 0, second: 4))
  )
  journal.record(
    .listen,
    book: book,
    point: layout.position(at: 68_000),
    heard: 12_000,
    heardRange: 44_000..<68_000,
    now: end
  )
  #expect(journal.days["2026-12-31"]?.listenedMs == 8_000)
  #expect(journal.days["2026-12-31"]?.first?.position.bookMs == 60_000)
  #expect(journal.days["2027-01-01"]?.listenedMs == 4_000)
  #expect(journal.days["2027-01-01"]?.first?.position.bookMs == 68_000)
  journal.record(.seek, book: book, point: layout.position(at: 100_000), heard: 32_000, now: end)
  #expect(journal.days["2027-01-01"]?.listenedMs == 4_000)
  let reloaded = ListeningJournal(files: files)
  await reloaded.prepare()
  #expect(reloaded.days["2026-12-31"]?.listenedMs == 8_000)
  #expect(reloaded.days["2027-01-01"]?.first?.position.bookMs == 100_000)
}

@Test func calendarKeepsLocalCalendarDaysAcrossDSTAndComputesWeeklyComparisons() throws {
  let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = zone
  let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 23)))
  let amounts: [String: Int64] = [
    "2026-02-27": 60_000, "2026-02-28": 60_000, "2026-03-01": 60_000,
    "2026-03-07": 180_000, "2026-03-08": 120_000, "2026-03-11": 180_000, "2026-03-12": 45_000,
  ]
  let period = ListeningPeriod(amounts: amounts, minutes: 2, ending: date, zone: zone)
  #expect(period.keys.count == 30 && Set(period.keys).count == 30)
  #expect(period.keys.last == "2026-03-12" && period.today == 45_000)
  #expect(period.latestWeek == 525_000 && period.priorWeek == 180_000)
  #expect(period.longestStreak == 3 && period.targetDays == 3 && period.mostListenedDay == "2026-03-11")
  #expect(ListeningPeriod(amounts: [:], minutes: 1, ending: date, zone: zone).mostListenedDay == nil)
}

@Test @MainActor func overlappingOrFilteredPagesDoNotTruncateAnOfflineIndex() async {
  let items = samples(4)
  let store = PageStore<BookSummary>()
  let first = await store.load { _ in Page(items: [items[0], items[0]], nextCursor: "two") }
  var fetched: [String?] = []
  let loaded = await store.load(more: true) { cursor in
    fetched.append(cursor)
    switch cursor {
    case "two": return Page(items: [items[0]], nextCursor: "three")
    case "three": return Page(items: [], nextCursor: "four")
    default: return Page(items: [items[0], items[1], items[1]], nextCursor: "five")
    }
  }
  #expect(first && loaded && fetched == ["two", "three", "four"])
  #expect(store.items.map(\.id) == [items[0].id, items[1].id] && store.nextCursor == "five")
  let loop = await store.load(more: true) { _ in Page(items: [items[2]], nextCursor: "two") }
  #expect(!loop && store.problem != nil && store.retryMore)
  #expect(store.items.count == 2 && store.nextCursor == "five")
  let retry = await store.load(more: store.retryMore) { cursor in
    #expect(cursor == "five")
    return Page(items: [items[2]], nextCursor: "six")
  }
  #expect(retry && store.problem == nil && store.items.count == 3)
  let refresh = await store.load { _ in throw ReaderError.network }
  #expect(!refresh && !store.retryMore && store.nextCursor == "six" && store.items.count == 3)
  let reset = await store.load(more: store.retryMore) { cursor in
    #expect(cursor == nil)
    return Page(items: [items[3]], nextCursor: "two")
  }
  #expect(reset && store.items.map(\.id) == [items[3].id] && store.nextCursor == "two")
  let blocked = await store.load(more: true) { _ in throw ReaderError.server(403, "DENIED") }
  #expect(!blocked && store.items.isEmpty && !store.loaded && !store.retryMore)
}

@Test @MainActor func duplicatePageBudgetStillPermitsAManualContinuationAndRejectsOldReads() async {
  let values = samples(2)
  let store = PageStore<BookSummary>()
  var calls = 0
  let bounded = await store.load { _ in
    calls += 1
    return Page(items: [], nextCursor: String(calls))
  }
  #expect(bounded && calls == 3 && store.nextCursor == "3" && store.items.isEmpty)
  let old = await store.load(more: true) { cursor in
    #expect(cursor == "3")
    await store.load(reset: true) { _ in Page(items: [values[0]], nextCursor: nil) }
    return Page(items: [values[1]], nextCursor: "old")
  }
  #expect(!old && store.items.map(\.id) == [values[0].id] && store.nextCursor == nil)
  let cancelled = await store.load { _ in
    store.cancelRead()
    return Page(items: [values[1]], nextCursor: nil)
  }
  #expect(!cancelled && !store.loading && store.items.map(\.id) == [values[0].id])
}

@Test @MainActor func longPageListDeduplicatesAcrossRefreshAndReusedCursors() async {
  struct Row: Decodable, Identifiable, Sendable { let id: Int }
  let store = PageStore<Row>()
  for i in 0..<500 {
    let start = i * 24
    let next = i == 499 ? nil : String(i + 1)
    await store.load(more: i > 0) { _ in
      let page = (max(0, start - 2)..<(start + 24)).map { Row(id: $0) }
      return Page(items: page, nextCursor: next)
    }
  }
  #expect(store.items.count == 12_000 && store.nextCursor == nil)
  #expect(store.items.enumerated().allSatisfy { $0.offset == $0.element.id })
  await store.load(reset: true) { _ in Page(items: [Row(id: 0)], nextCursor: "1") }
  await store.load(more: true) { _ in Page(items: [Row(id: 1)], nextCursor: nil) }
  #expect(store.items.map(\.id) == [0, 1] && store.problem == nil)
}

@Test func quickSelectionsRespectOriginalOrderAvailabilityAndExistingItems() async throws {
  let tracks = (1...150).map { ordinal in
    Track(trackId: ReaderID(), ordinal: ordinal, offsetMs: Int64(ordinal - 1) * 9000, durationMs: 9000, label: nil)
  }
  let timeline = try Timeline(mediaVersionId: ReaderID(), durationMs: 150 * 9000, tracks: tracks)
  let included: Set<ReaderID> = [tracks[19].id, tracks[22].id]
  let selected: Set<ReaderID> = [tracks[21].id, tracks[0].id]
  let all = try await TrackResults.matching("", in: timeline, excluding: included)
  let next = all.upcoming(from: 20, excluding: selected)
  #expect(next.count == 50 && next.prefix(5).map(\.ordinal) == [21, 24, 25, 26, 27])
  #expect(all.upcoming(from: 149, excluding: []).map(\.ordinal) == [149, 150])
  #expect(all.upcoming(from: 151, excluding: []).isEmpty)
  let filtered = try await TrackResults.matching(
    "2-8、21-25",
    in: timeline,
    excluding: included,
    available: [1, 3, 6, 8, 9, 20, 21, 22, 23, 24]
  )
  let picks = filtered.upcoming(from: 5, excluding: selected)
  #expect(picks.map(\.ordinal) == [6, 8, 21, 24])
  let chosen = selected.union(picks.map(\.id))
  let sizes = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, Int64($0.ordinal) * 1024) })
  let review = TrackReview(timeline: timeline, selected: chosen, sizes: sizes)
  #expect(review.tracks.map(\.ordinal) == [1, 6, 8, 21, 22, 24])
  #expect(review.bytes == 82 * 1024 && review.durationMs == 54_000)
  #expect(TrackReview(timeline: timeline, selected: chosen, sizes: [:]).bytes == nil)
  #expect(TrackReview(timeline: timeline, selected: [], sizes: sizes).bytes == nil)
}

@Test func repeatedHomeItemsKeepTheirFirstOccurrenceAcrossRefreshAndColdPreview() async throws {
  let books = samples(14)
  let repeated = Array(repeating: books[0], count: 13) + Array(books.dropFirst())
  let ids = books.map(\.id)
  let data = try JSONSerialization.data(withJSONObject: [
    "counts": ["readable_items": 14, "completed_items": 1, "in_progress_items": 4],
    "recently_added": try JSONSerialization.jsonObject(with: Wire.encode(repeated)),
    "continue_series": try JSONSerialization.jsonObject(with: Wire.encode([books[1], books[1], books[0]])),
  ])
  let api = try Fixture.client(Stub { _, _ in Response(200, data: data) })
  let home = try await api.home(library: nil)
  #expect(home.recentlyAdded.count == ids.count)
  #expect(home.continueSeries.map(\.id) == [ids[1], ids[0]])
  let snapshot = HomePreview(home, library: nil)
  #expect(snapshot.display.recentlyAdded.map(\.id) == Array(ids.prefix(12)))
  var old = try #require(JSONSerialization.jsonObject(with: Wire.encode(snapshot)) as? [String: Any])
  let rows = try #require(old["recently_added"] as? [[String: Any]])
  old["recently_added"] = [rows[0], rows[0], rows[1]]
  let saved = try Wire.decode(HomePreview.self, from: JSONSerialization.data(withJSONObject: old))
  #expect(saved.display.recentlyAdded.map(\.id) == [ids[0], ids[1]])
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(ReaderID().description)
  defer { try? FileManager.default.removeItem(at: root) }
  let cache = LibraryCache(identity: api.identity, root: root)
  await cache.store(saved)
  let cold = LibraryCache(identity: api.identity, root: root)
  #expect(await cold.preview(nil)?.recentlyAdded.map(\.id) == [ids[0], ids[1]])
}

@Test func libraryPagingAdvancesThroughADuplicatePageAndRejectsALoop() async throws {
  let first = ReaderID()
  let last = ReaderID()
  let api = try Fixture.client(
    Stub { _, count in
      let id = count < 3 ? first : last
      let next = count < 3 ? ",\"next_cursor\":\"p\(count + 1)\"" : ""
      return Response(
        200,
        data: Data(
          """
          {"items":[{"library_id":"\(id)","name":"书库\(count)","availability":"online"}]\(next)}
          """.utf8
        )
      )
    }
  )
  #expect(try await api.libraries().map(\.id) == [first, last])
  let loop = try Fixture.client(
    Stub { _, count in
      let cursor = count.isMultiple(of: 2) ? "second" : "first"
      return Response(
        200,
        data: Data(
          """
          {"items":[{"library_id":"\(first)","name":"书库","availability":"online"}],"next_cursor":"\(cursor)"}
          """.utf8
        )
      )
    }
  )
  await #expect(throws: ReaderError.invalidResponse) { try await loop.libraries() }
}
