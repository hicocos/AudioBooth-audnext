import Foundation
import Testing

@testable import AudnextCore

@Test func anOnlineVersionIsNotEvidenceOfADownload() throws {
  let version = ReaderID()
  let local = LocalTracks(version: version, available: [1, 4])
  #expect(!LocalTracks.useInAlbum(online: true, preferred: version, choice: nil, licensed: nil))
  #expect(!LocalTracks.useInAlbum(online: true, preferred: nil, choice: nil, licensed: local))
  #expect(!LocalTracks.useInAlbum(online: true, preferred: ReaderID(), choice: nil, licensed: local))
  #expect(LocalTracks.useInAlbum(online: true, preferred: version, choice: nil, licensed: local))
  #expect(!LocalTracks.useInAlbum(online: true, preferred: version, choice: false, licensed: local))
  #expect(LocalTracks.useInAlbum(online: false, preferred: nil, choice: false, licensed: local))
  #expect(LocalTracks.useInAlbum(online: true, preferred: nil, choice: true, licensed: local))
}

@Test func previewKeepsTheCardSeparateFromRightsAndExactPlaybackTime() throws {
  let edition = Edition()
  let book = try Wire.decode(BookDetail.self, from: edition.detail)
  let preview = AlbumPreview(book, at: 12_123)
  #expect(preview.matches(book) && preview.positionMs == 12_123)
  #expect(!preview.matches(try Wire.decode(BookDetail.self, from: Edition().detail)))
  let unrelated = try #require(Cover(path: "/api/v1/media/\(ReaderID())/covers/\(ReaderID())"))
  let card = AlbumPreview(
    id: book.id,
    title: book.title,
    version: ReaderID(),
    cover: unrelated,
    duration: 45_001,
    position: 59_500
  )
  #expect(card.cover == nil && card.positionMs == nil && !card.matches(book))
  let wrongLibrary = AlbumPreview(id: book.id, title: book.title, version: book.mediaVersionId, library: ReaderID())
  #expect(!wrongLibrary.matches(book))
  #expect(try PlayRequest(book.id, title: book.title).start(in: book.checkedTimeline()) == nil)
}

private struct AlbumFixture {
  let owner = ReaderIdentity(origin: Fixture.origin, userId: ReaderID(), deviceId: ReaderID())
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(ReaderID().description)
  var directory: URL { root.appendingPathComponent("Audnext/\(owner.deviceKey)") }
  var cache: LibraryCache { LibraryCache(identity: owner, root: root) }
  func make(_ edition: Edition = Edition(), text: String = "缓存的简介") throws -> BookDetail {
    var raw = try #require(JSONSerialization.jsonObject(with: edition.detail) as? [String: Any])
    raw["favorite"] = true
    raw["permissions"] = ["download": true, "play": true]
    raw["description"] = text
    return try Wire.decode(from: JSONSerialization.data(withJSONObject: raw))
  }
  func files() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]).filter {
      $0.lastPathComponent.hasPrefix("detail-")
    }
  }
  func save(_ book: BookDetail, to cache: LibraryCache) async throws {
    let ticket = try #require(await cache.startAlbum(book.id))
    await cache.storeAlbum(book, ticket: ticket)
  }
  func clean() { try? FileManager.default.removeItem(at: root) }
}

@Test func cachedDetailsNeverCarryGrantsOrCrossAccountsEditionsOrDevices() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let book = try f.make()
  let cache = f.cache
  try await f.save(book, to: cache)
  let reopened = f.cache
  for target in [cache, reopened] {
    let display = try #require(await target.album(book.id, matching: AlbumPreview(book)))
    #expect(
      !display.book.canPlay && !display.book.permissions.play && !display.book.permissions.download
        && !display.book.favorite
    )
    #expect(display.book.description == book.description && display.book.timeline == book.timeline)
    let results = try await ChapterSearch(term: "下集", reversed: false).results(in: #require(display.book.timeline))
    #expect(results == [1])
    let different = AlbumPreview(id: book.id, title: book.title, version: ReaderID())
    #expect(await target.album(book.id, matching: different) == nil)
    #expect(await target.album(book.id) != nil)
  }
  for owner in [
    ReaderIdentity(origin: f.owner.origin, userId: ReaderID(), deviceId: f.owner.deviceId),
    ReaderIdentity(origin: f.owner.origin, userId: f.owner.userId, deviceId: ReaderID()),
    ReaderIdentity(origin: try Origin("https://other.example.org"), userId: f.owner.userId, deviceId: f.owner.deviceId),
  ] {
    #expect(await LibraryCache(identity: owner, root: f.root).album(book.id) == nil)
  }
  let display = try #require(await cache.album(book.id))
  #expect(await cache.album(book.id, now: display.savedAt.addingTimeInterval(43_199)) != nil)
  #expect(await cache.album(book.id, now: display.savedAt.addingTimeInterval(43_200)) == nil)
  #expect(try f.files().isEmpty)
}

@Test func coldAlbumCacheRejectsMalformedOrMismatchedFilesAndStripsInjectedRights() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let book = try f.make()
  let cache = f.cache
  try await f.save(book, to: cache)
  let file = try #require(try f.files().first)
  var contents = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
  contents["book"] = try JSONSerialization.jsonObject(with: Wire.encode(book))
  try JSONSerialization.data(withJSONObject: contents).write(to: file)
  let clean = try #require(await f.cache.album(book.id))
  #expect(!clean.book.canPlay && !clean.book.favorite && !clean.book.permissions.download)
  contents["book"] = try JSONSerialization.jsonObject(with: Wire.encode(f.make()))
  try JSONSerialization.data(withJSONObject: contents).write(to: file)
  #expect(await f.cache.album(book.id) == nil)
  #expect(try f.files().isEmpty)
  try await f.save(book, to: cache)
  try Data("broken".utf8).write(to: #require(try f.files().first))
  #expect(await f.cache.album(book.id) == nil)
  #expect(try f.files().isEmpty)
}

@Test func newerAlbumResponsesRevocationAndSignOutWinOverAbandonedWrites() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let old = try f.make(edition)
  let new = try f.make(edition, text: "新版")
  let cache = f.cache
  let first = try #require(await cache.startAlbum(old.id))
  try await f.save(new, to: cache)
  await cache.storeAlbum(old, ticket: first)
  #expect(await f.cache.album(new.id)?.book.description == "新版")
  let revoked = try #require(await cache.startAlbum(old.id))
  await cache.discardAlbum(new.id)
  await cache.storeAlbum(old, ticket: revoked)
  #expect(await cache.album(new.id) == nil)
  try await f.save(new, to: cache)
  let late = try #require(await cache.startAlbum(new.id))
  await cache.clear(closing: true)
  await cache.storeAlbum(new, ticket: late)
  #expect(await cache.startAlbum(new.id) == nil)
  #expect(await f.cache.album(new.id) == nil)
}

@Test func detailDiskLimitsAndCoverBudgetAreIndependent() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let cache = f.cache
  let cover = try #require(Cover(path: "/api/v1/media/\(ReaderID())/covers/\(ReaderID())"))
  await cache.store(Data([1, 2, 3]), for: cover, size: 360)
  var saved = [ReaderID]()
  for _ in 0..<31 {
    let book = try f.make()
    try await f.save(book, to: cache)
    saved.append(book.id)
  }
  #expect(try f.files().count == 24)
  #expect(await f.cache.album(saved[0]) == nil)
  #expect(await f.cache.album(saved[30]) != nil)
  let new = Edition()
  let larger = String(repeating: "x", count: 3 * 1024 * 1024)
  for _ in 0..<6 {
    try await f.save(f.make(text: larger), to: cache)
  }
  let bytes = try f.files().reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
  #expect(bytes <= 16 * 1024 * 1024 && bytes >= 15 * 1024 * 1024)
  try await f.save(f.make(new), to: cache)
  try await f.save(f.make(new, text: String(repeating: "x", count: 4 * 1024 * 1024)), to: cache)
  #expect(await cache.album(new.item) == nil)
  #expect(await f.cache.album(new.item) == nil)
  #expect(await f.cache.cover(cover, size: 120) == Data([1, 2, 3]))
}

private extension AlbumFixture {
  func api(_ stub: Stub) throws -> ReaderAPI {
    try ReaderAPI(
      site: Site(origin: owner.origin, store: MemoryStore(), transport: stub),
      tokens: Credentials(Fixture.auth(user: owner.userId), origin: owner.origin),
      remember: false,
      cacheRoot: root
    )
  }
}

@Test func explicitDenialSupersedesAnOlderInFlightBookResponse() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let gate = AsyncStream<Void>.makeStream()
  let start = AsyncStream<Void>.makeStream()
  let stub = Stub { _, call in
    switch call {
    case 1:
      start.continuation.finish()
      for await _ in gate.stream { break }
      return Response(200, data: edition.detail)
    case 2: return Response(403)
    default: return Response(200, data: edition.detail)
    }
  }
  let api = try f.api(stub)
  try await f.save(f.make(edition), to: api.cache)
  let slow = Task { try await api.book(edition.item, cacheDetails: true) }
  for await _ in start.stream { break }
  do {
    _ = try await api.book(edition.item)
    Issue.record("Expected the station to reject access")
  } catch { #expect((error as? ReaderError)?.deniesBook == true) }
  gate.continuation.finish()
  let stale = try? await slow.value
  #expect(stale == nil)
  #expect(await api.cache.album(edition.item) == nil)
  #expect(try await api.book(edition.item).canPlay)
}

@Test func aClosedCacheCannotEraseTheNextLoginOfTheSameDevice() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let book = try f.make()
  let earlier = f.cache
  let next = f.cache
  try await f.save(book, to: earlier)
  await earlier.clear(closing: true)
  try await f.save(book, to: next)
  await earlier.clear()
  await earlier.clear(closing: true)
  #expect(await f.cache.album(book.id) != nil)
}
