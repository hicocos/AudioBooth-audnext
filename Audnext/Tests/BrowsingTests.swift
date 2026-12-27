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

@Test @MainActor func clockAndIndexedBookmarksSurviveReopen() throws {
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
  restored.prepare()
  restored.prepareNotes()
  #expect(restored.days[key]?.first?.heard == 1000 && restored.days[key]?.first?.position == point)
  #expect(restored.notes[book.id]?.first?.mark.note == "想重听")
  #expect(restored.notes[book.id]?.first?.chapter == "下集")
  try restored.remove(day: key)
  restored.removeMark(mark)
  #expect(restored.days.isEmpty && restored.notes[book.id]?.isEmpty == true)
}
