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

@MainActor private func albumLibrary(_ api: ReaderAPI) throws -> ReaderLibrary {
  ReaderLibrary(
    api: api,
    rules: try Wire.decode(
      from: Data(#"{"name":"书房","setup_required":false,"maintenance":false,"web_playback":true}"#.utf8)
    ),
    settings: ReaderSettings(scope: "album.\(api.identity.userId)")
  )
}

@Test @MainActor func coldDetailsStayReadableDuringOutageThenRefreshInPlaceAndRespectDenial() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let book = try f.make(edition)
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { request, index in
    guard request.url?.path.hasSuffix("/\(edition.item)") == true else { return Response(404) }
    switch index {
    case 1:
      for await _ in gate.stream { break }
      return Response(503)
    case 2: return Response(200, data: edition.detail)
    default: return Response(410)
    }
  }
  let seed = try f.api(stub)
  try await f.save(book, to: seed.cache)
  let api = try f.api(stub)
  let library = try albumLibrary(api)
  await api.onDenied { [weak library] id in library?.deny(id) }
  let page = AlbumPage()
  let pending = Task { await page.load(book.id, preview: AlbumPreview(book), library: library, online: true) }
  for _ in 0..<500 {
    if page.snapshot != nil, await stub.all().count == 3 { break }
    try await Task.sleep(for: .milliseconds(4))
  }
  #expect(await stub.all().count == 3)
  #expect(page.snapshot?.book.description == "缓存的简介" && page.live == nil && page.loading)
  #expect(page.snapshot?.book.canPlay == false && library.favorites[book.id] == nil)
  gate.continuation.finish()
  await pending.value
  #expect(page.problem?.contains("缓存") == true && !page.loading && page.live == nil)
  #expect(page.snapshot?.book.timeline == book.timeline)
  await page.load(book.id, preview: nil, library: library, online: false)
  #expect(await stub.all().count == 3)
  #expect(page.snapshot?.book.timeline == book.timeline && page.live == nil)
  await page.load(book.id, preview: nil, library: library, online: true)
  #expect(page.live?.canPlay == true && page.problem == nil)
  #expect(library.favorites[book.id] == false && page.snapshot?.book.canPlay == false)
  await page.load(book.id, preview: nil, library: library, online: true)
  #expect(page.live == nil && page.snapshot == nil && page.restricted)
  #expect(library.favorites[book.id] == nil && library.deniedBooks[book.id] != nil)
  await page.load(book.id, preview: nil, library: library, online: false)
  #expect(page.snapshot == nil && page.live == nil)
}

@Test @MainActor func staleDetailDoesNotOverrideARefreshOrAuthorizeAnOfflineCopy() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let gate = AsyncStream<Void>.makeStream()
  let started = AsyncStream<Void>.makeStream()
  let fresh = try Wire.encode(f.make(edition, text: "新简介"))
  let stub = Stub { request, call in
    guard request.url?.path.hasSuffix("/\(edition.item)") == true else { return Response(404) }
    if call == 1 {
      started.continuation.finish()
      for await _ in gate.stream { break }
      return Response(200, data: edition.detail)
    }
    return Response(200, data: fresh)
  }
  let api = try f.api(stub)
  let library = try albumLibrary(api)
  let page = AlbumPage()
  let pending = Task { await page.load(edition.item, preview: nil, library: library, online: true) }
  for await _ in started.stream { break }
  await page.load(edition.item, preview: nil, library: library, online: true)
  gate.continuation.finish()
  await pending.value
  #expect(page.live?.description == "新简介")
  #expect(library.favorites[edition.item] == true)
  await page.load(edition.item, preview: nil, library: library, online: false)
  #expect(page.live == nil && page.snapshot?.book.canPlay == false)
  page.expire(at: Date().addingTimeInterval(43_201))
  #expect(page.snapshot == nil && page.problem?.contains("过期") == true)
}

@Test func offlineDirectorySearchIncludesOnlyMatchingUnexpiredCardsWithoutADownload() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let book = try f.make()
  let other = try f.make()
  let cache = f.cache
  try await f.save(book, to: cache)
  try await f.save(other, to: cache)
  let reopened = f.cache
  let entries = await reopened.albums()
  #expect(Set(entries.map(\.id)) == [book.id, other.id])
  let row = try #require(entries.first { $0.id == book.id })
  #expect(row.matches("  岸 ", library: nil, excluding: [other.id]))
  #expect(!row.matches("海", library: ReaderID(), excluding: []))
  #expect(!row.matches("海", library: nil, excluding: [book.id]))
  #expect(!row.matches("内陆", library: nil, excluding: []))
  #expect(!row.matches("", library: nil, excluding: [], now: row.expiresAt))
  await reopened.discardAlbum(book.id)
  #expect(await reopened.albums().map(\.id) == [other.id])
  #expect(await reopened.albums(now: Date().addingTimeInterval(43_201)).isEmpty)
  #expect(try f.files().isEmpty)
}

@Test @MainActor func temporaryProxyFailureCanOfferOnlyALicensedMatchingDownload() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let copy = try authorizedBook(edition)
  let other = ReaderID()
  let preview = AlbumPreview(copy.book)
  let api = try f.api(
    Stub { request, count in
      guard request.url?.path.hasSuffix("/\(edition.item)") == true else { throw ReaderError.network }
      switch count {
      case 1, 2: return Response(502)
      case 3: return Response(503)
      case 4: throw ReaderError.network
      default: return Response(403)
      }
    }
  )
  let library = try albumLibrary(api)
  let files = try DeviceFiles(identity: api.identity, root: f.root)
  try files.save(copy, as: copy.file)
  let downloads = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  try await f.save(copy.book, to: api.cache)
  let page = AlbumPage()
  func local(_ version: ReaderID? = nil) -> OfflineBook? {
    page.localAlternative(edition.item, version: version, preview: preview, downloads: downloads)
  }
  #expect(local() == nil)
  await page.load(edition.item, preview: preview, library: library, online: true)
  #expect(page.live == nil && page.snapshot?.book.canPlay == false)
  #expect(local()?.id == copy.id && local(other) == nil)
  let start = try await downloads.start(#require(local()?.id))
  #expect(start.version == copy.id)
  await page.load(edition.item, preview: preview, library: library, online: true)
  #expect(local() == nil)
  await page.load(edition.item, preview: preview, library: library, online: true)
  #expect(local()?.id == copy.id)
  downloads.connectivity(true, permitsDownloads: false)
  #expect(local() == nil)
  downloads.connectivity(true, permitsDownloads: true)
  downloads.observeDenial(edition.item)
  #expect(local() == nil)
  await page.load(edition.item, preview: preview, library: library, online: true)
  #expect(page.restricted && local() == nil)
}

@Test @MainActor func clearingCachedAlbumsAlsoDropsOpenPreviewsButKeepsLiveBooks() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let api = try f.api(Stub { _, _ in Response(200, data: edition.detail) })
  let library = try albumLibrary(api)
  let page = AlbumPage()
  try await f.save(f.make(edition), to: api.cache)
  await page.load(edition.item, preview: nil, library: library, online: false)
  library.deny(ReaderID())
  page.checkCache(library)
  #expect(page.snapshot?.book.id == edition.item)
  await library.cache.clear()
  library.clearedPreviews()
  page.checkCache(library)
  #expect(page.live == nil && page.snapshot == nil && !page.restricted && page.problem?.contains("清除") == true)
  await page.load(edition.item, preview: nil, library: library, online: true)
  await library.cache.clear()
  library.clearedPreviews()
  page.checkCache(library)
  #expect(page.live?.canPlay == true && page.snapshot == nil && page.problem == nil)
  await page.load(edition.item, preview: nil, library: library, online: false)
  #expect(page.snapshot == nil && page.live == nil)
}

@Test func cachedCardIndexFollowsEditionChangesRevocationMemoryWarningsAndExpiry() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let edition = Edition()
  let book = try f.make(edition)
  let cache = f.cache
  try await f.save(book, to: cache)
  let initial = try #require(await cache.albums().first)
  #expect(initial.preview == AlbumPreview(book))
  #expect(!initial.matches("", library: nil, excluding: [], now: initial.savedAt.addingTimeInterval(-1)))
  let cold = f.cache
  let loaded = try #require(await cold.albums().first)
  #expect(loaded.preview == initial.preview)
  let next = try f.make()
  var raw = try #require(JSONSerialization.jsonObject(with: Wire.encode(next)) as? [String: Any])
  raw["item_id"] = book.id.description
  raw["title"] = "同一本书的新版本"
  let replacement = try Wire.decode(BookDetail.self, from: JSONSerialization.data(withJSONObject: raw))
  try await f.save(replacement, to: cold)
  #expect(await cold.albums().map(\.preview) == [AlbumPreview(replacement)])
  await cold.releaseMemory()
  #expect(await cold.albums().map(\.preview) == [AlbumPreview(replacement)])
  #expect(await cold.album(book.id, matching: initial.preview) == nil)
  #expect(await cold.album(book.id)?.book.timeline == next.timeline)
  await cold.discardAlbum(book.id)
  #expect(await cold.albums().isEmpty)
  try await f.save(book, to: cold)
  #expect(await cold.albums(now: Date().addingTimeInterval(AlbumSnapshot.lifetime + 1)).isEmpty)
  #expect(await f.cache.albums().isEmpty)
}

@Test func cachedCardsReadOnlyMetadataAndNeverBypassTimelineValidation() async throws {
  let f = AlbumFixture()
  defer { f.clean() }
  let book = try f.make()
  try await f.save(book, to: f.cache)
  let file = try #require(try f.files().first)
  var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
  var metadata = try #require(raw["book"] as? [String: Any])
  var timeline = try #require(metadata["timeline"] as? [String: Any])
  timeline["tracks"] = []
  metadata["timeline"] = timeline
  raw["book"] = metadata
  try JSONSerialization.data(withJSONObject: raw).write(to: file)
  let cold = f.cache
  #expect(await cold.albums().map(\.preview) == [AlbumPreview(book)])
  #expect(await cold.album(book.id) == nil)
  #expect(await cold.albums().isEmpty)
  timeline["media_version_id"] = ReaderID().description
  metadata["timeline"] = timeline
  raw["book"] = metadata
  try JSONSerialization.data(withJSONObject: raw).write(to: file)
  #expect(await f.cache.albums().isEmpty)
  #expect(try f.files().isEmpty)
}
