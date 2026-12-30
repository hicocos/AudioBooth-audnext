import Foundation
import Testing

@testable import AudnextCore

private extension Edition {
  func row(_ number: Int, valid: Bool = true) -> String {
    let first = number == 1
    return """
      {"item":{"item_id":"\(item)","title":"海岸","availability":"available","media_version_id":"\(version)","duration_ms":150000},
      "media_version_id":"\(version)","playable":\(valid),
      "track":{"track_id":"\(first ? self.first : second)","ordinal":\(number),"offset_ms":\(first ? 0 : 60000),"duration_ms":\(first ? 60000 : 90000)}}
      """
  }

  func membership(_ ids: [ReaderID]? = nil) throws -> Response {
    let members = ids ?? [first, second]
    let json = try JSONSerialization.data(withJSONObject: [
      "media_version_id": version.description, "track_ids": members.map(\.description),
    ])
    return Response(200, data: json)
  }
}

private func shelfPage(_ rows: [String], next: String? = nil) -> Data {
  let cursor = next.map { "\"" + $0 + "\"" } ?? "null"
  return Data(
    """
    {"items":[\(rows.joined(separator: ","))],"next_cursor":\(cursor)}
    """.utf8
  )
}

private func shelf(_ rows: [String], next: String? = nil) throws -> Page<FavoriteTrack> {
  try Wire.decode(from: shelfPage(rows, next: next))
}

@Test func singleTapUsesVisibleFavoritePrefixAndOnlyChecksChosenAlbum() async throws {
  let edition = Edition()
  let other = Edition()
  let stub = Stub { request, _ in
    #expect(request.url?.path.hasSuffix("/track-favorites/\(edition.item)") == true)
    return try edition.membership()
  }
  let api = try Fixture.client(stub)
  let page = try shelf([other.row(2), edition.row(1), edition.row(1), edition.row(2)], next: "later")
  let selected = CollectionMember(edition.item, track: edition.first)
  let start = try await api.favoriteStart(album: nil, visible: page, selected: selected)
  #expect(start.exact && start.current.id == selected && start.earlier.map(\.itemId) == [other.item])
  #expect(start.following.count == 1 && start.source.hasMore)
  #expect(await stub.all().isEmpty)
  let result = try await api.resolveFavorites([start.current] + start.following, source: start.source, exact: true)
  #expect(result.entries.first?.id == selected && result.source.next == "later")
  #expect(await stub.all().count == 1)
  await #expect(throws: FavoriteStart.missing) {
    try await api.favoriteStart(album: nil, visible: page, selected: CollectionMember(other.item, track: other.first))
  }
  #expect(await stub.all().count == 1)
}

@Test func failedFavoritePageRetriesOriginalCursorAndSkipsDuplicatesWithoutEatingTheTail() async throws {
  let book = Edition()
  let other = Edition()
  let stub = Stub { request, attempt in
    let query = request.url?.query ?? ""
    if request.url?.path.hasSuffix("/track-favorites") == true {
      #expect(query.contains("item_id=\(book.item)"))
      #expect(query.contains("limit=100"))
      if query.contains("cursor=later") {
        return Response(200, data: shelfPage([book.row(1), other.row(1), book.row(2, valid: false)], next: "tail"))
      }
      #expect(query.contains("cursor=tail"))
      if attempt == 2 { return Response(503) }
      return Response(200, data: shelfPage([book.row(2)]))
    }
    return try book.membership()
  }
  let api = try Fixture.client(stub)
  let start = try await api.favoriteStart(album: book.item, visible: shelf([book.row(1)], next: "later"))
  await #expect(throws: ReaderError.self) { try await api.resolveFavorites([], source: start.source) }
  #expect(start.source.next == "later")
  let result = try await api.resolveFavorites([], source: start.source)
  #expect(result.entries.map(\.itemId) == [book.item])
  #expect(result.entries.first?.selection?.track.id == book.second)
  #expect(!result.source.hasMore && result.membership?.trackIds.count == 2)
  #expect(await stub.all().count == 5)
}

@Test func favoriteMembershipIsCurrentForEveryTransitionAndSharedOnlyWithinThatTransition() async throws {
  let book = Edition()
  let stub = Stub { request, call in
    #expect(request.url?.path.hasSuffix("/\(book.item)") == true)
    return try book.membership(call < 3 ? [book.second] : [book.first])
  }
  let api = try Fixture.client(stub)
  let start = try await api.favoriteStart(album: nil, visible: shelf([book.row(1), book.row(2)], next: "later"))
  let candidates = [start.current] + start.following
  await #expect(throws: FavoriteStart.missing) {
    try await api.resolveFavorites(candidates, source: start.source, exact: true)
  }
  let second = try await api.resolveFavorites(candidates, source: start.source)
  #expect(second.entries.count == 1 && second.entries.first?.selection?.track.id == book.second)
  let first = try await api.resolveFavorites(candidates, source: start.source)
  #expect(first.entries.count == 2 && first.entries.first?.selection?.track.id == book.first)
  #expect(await stub.all().count == 3)
}

@Test func favoriteCursorLoopSpanningTheScrolledPrefixIsRejected() async throws {
  let book = Edition()
  let stub = Stub { _, _ in
    Response(200, data: shelfPage([book.row(2)], next: "earliest"))
  }
  let api = try Fixture.client(stub)
  let start = try await api.favoriteStart(
    album: nil,
    visible: shelf([book.row(1)], next: "later"),
    visited: ["earliest"]
  )
  await #expect(throws: ReaderError.self) { try await api.resolveFavorites([], source: start.source) }
  #expect(await stub.all().count == 1)
  #expect(start.source.next == "later")
}

@Test func favoriteLookupDoesNotConvertAQuotaOrNetworkErrorIntoASkip() async throws {
  let book = Edition()
  let second = Edition()
  let stub = Stub { request, call in
    if request.url?.path.hasSuffix("/\(book.item)") == true {
      if call == 1 { return Response(429) }
      return Response(403)
    }
    return try second.membership()
  }
  let api = try Fixture.client(stub)
  let start = try await api.favoriteStart(album: nil, visible: shelf([book.row(1), second.row(2)]))
  let candidates = [start.current] + start.following
  await #expect(throws: ReaderError.self) { try await api.resolveFavorites(candidates, source: start.source) }
  #expect(await stub.all().count == 1)
  let result = try await api.resolveFavorites(candidates, source: start.source)
  #expect(result.entries.map(\.itemId) == [second.item])
  #expect(await stub.all().count == 3)
}

@MainActor private extension PlaybackRig {
  func playShelf(startOn: Int = 1, visible: [Int] = [1], later: Bool = true) async throws {
    player.supportsFavorites = true
    let page = try shelf(visible.map { edition.row($0) }, next: later ? "more" : nil)
    let selected: CollectionMember? =
      startOn == 0 ? nil : CollectionMember(edition.item, track: startOn == 1 ? edition.first : edition.second)
    let start = try await player.api.favoriteStart(album: edition.item, visible: page, selected: selected)
    player.play(start.current, then: start.following, precededBy: start.earlier, favorites: start.source)
    await player.operation?.value
  }

  func finishFavoriteStep() async {
    await player.favoriteJob?.value
    await player.operation?.value
  }
}

@Test @MainActor func favoritePageCanExtendSleepByOneAndStopOnTheLastTrackWithoutAnotherSlot() async throws {
  let rig = try PlaybackRig(favorites: { book, path, _ in
    if path.hasSuffix("/track-favorites") { return Response(200, data: shelfPage([book.row(1), book.row(2)])) }
    return try book.membership()
  })
  defer { rig.clean() }
  let player = rig.player
  try await rig.playShelf()
  #expect(player.current?.id == rig.episodes[0].id && player.state == .playing && player.queue.isEmpty)
  #expect(player.hasSequence && player.canNext && player.selectionCount == "1+")
  #expect(rig.output.info?.hasNext == true && rig.output.info?.favorite == true)
  #expect(await rig.requests.count("/api/v1/me/track-favorites") == 0)
  #expect(await rig.requests.count("/api/v1/me/track-favorites/\(rig.edition.item)") == 1)
  player.setSleep(chapters: 1)
  #expect(player.extendedChapterPlan == .episodes(2))
  player.extendSleepByOne()
  rig.output.tick(60_000)
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[1].id && player.state == .playing)
  #expect(player.sleep == .episodes(1) && !player.canNext && player.selectionCount == "2")
  #expect(player.preceding.map(\.id) == [rig.episodes[0].id])
  #expect(await rig.requests.count("/api/v1/playback/sessions") == 1)
  #expect(await rig.requests.count("/api/v1/me/track-favorites/\(rig.edition.item)") == 2)
  rig.output.tick(90_000)
  #expect(player.state == .paused && player.resumeAtChapter && player.sleep == nil)
  #expect(player.positionMs == 150_000 && player.current?.selection?.track.id == rig.edition.second)
  await player.shutDown()
}

@Test(arguments: [false, true]) @MainActor
func manualAndAutomaticNextKeepTheCurrentTrackOnPageErrorAndRetryOnce(ended: Bool) async throws {
  let rig = try PlaybackRig(favorites: { book, path, count in
    if path.hasSuffix("/track-favorites") {
      return count == 1 ? Response(503) : Response(200, data: shelfPage([book.row(2)]))
    }
    return try book.membership()
  })
  defer { rig.clean() }
  let player = rig.player
  try await rig.playShelf()
  player.setSleep(chapters: 2)
  let output = rig.output.current
  rig.output.tick(20_000)
  if ended { rig.output.tick(60_000) } else { rig.output.control?(.next) }
  await rig.finishFavoriteStep()
  #expect(player.favoriteIssue != nil && player.favoriteRetry != nil && !player.checkingFavorites)
  #expect(player.sleep == .episodes(2) && player.current?.id == rig.episodes[0].id && player.moreFavorites)
  #expect(player.positionMs == (ended ? 60_000 : 20_000))
  #expect(player.state == (ended ? .paused : .playing) && player.wantsPlayback != ended)
  if !ended { #expect(rig.output.current == output) }
  player.retryFavorites()
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[1].id && player.state == .playing && player.favoriteIssue == nil)
  #expect(player.sleep == .episodes(1))
  #expect(await rig.requests.count("/api/v1/me/track-favorites") == 2)
  await player.shutDown()
}

@Test @MainActor func sleepingAtThePageBoundaryDoesNotReadAheadAndResumesOnTheNextTrack() async throws {
  let rig = try PlaybackRig(favorites: { book, path, _ in
    if path.hasSuffix("/track-favorites") { return Response(200, data: shelfPage([book.row(2)])) }
    return try book.membership()
  })
  defer { rig.clean() }
  let player = rig.player
  try await rig.playShelf()
  player.setSleep(chapters: 1)
  rig.output.tick(60_000)
  await rig.finishFavoriteStep()
  #expect(player.state == .paused && player.resumeAtChapter && player.sleep == nil)
  #expect(player.current?.id == rig.episodes[0].id && player.canNext)
  #expect(await rig.requests.count("/api/v1/me/track-favorites") == 0)
  player.releasePausedSession()
  await player.operation?.value
  rig.output.control?(.play)
  await rig.finishFavoriteStep()
  #expect(player.state == .playing && player.current?.id == rig.episodes[1].id)
  #expect(player.preceding.map(\.id) == [rig.episodes[0].id])
  #expect(await rig.requests.count("/api/v1/me/track-favorites") == 1)
  await player.shutDown()
}

@Test @MainActor func exactFavoriteDoesNotPlayRemovedAudioButPlayAllSkipsToNextCurrentEntry() async throws {
  let rig = try PlaybackRig(favorites: { book, path, _ in
    if path.hasSuffix("/track-favorites") { return Response(200, data: shelfPage([book.row(2)])) }
    return try book.membership([book.second])
  })
  defer { rig.clean() }
  let player = rig.player
  try await rig.playShelf()
  #expect(player.state == .failed(ReaderError.message(FavoriteStart.missing)))
  #expect(await rig.requests.count("/api/v1/me/track-favorites") == 0)
  #expect(rig.output.playRates.isEmpty)
  try await rig.playShelf(startOn: 0)
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[1].id && player.state == .playing)
  #expect(player.preceding.isEmpty && !player.canNext)
  #expect(await rig.requests.count("/api/v1/me/track-favorites") == 1)
  await player.shutDown()
}

@Test(arguments: ["pause", "stop", "seek", "edit", "replace", "shutdown"]) @MainActor
func abandonedFavoritePageDoesNotUndoNewPlaybackOrAnEditedQueue(_ action: String) async throws {
  let started = AsyncStream<Void>.makeStream()
  let gate = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(favorites: { book, path, _ in
    if path.hasSuffix("/track-favorites") {
      started.continuation.finish()
      for await _ in gate.stream { break }
      return Response(200, data: shelfPage([book.row(2)]))
    }
    return try book.membership()
  })
  defer { gate.continuation.finish(); rig.clean() }
  let player = rig.player
  try await rig.playShelf()
  rig.output.tick(12_000)
  player.next()
  let job = try #require(player.favoriteJob)
  for await _ in started.stream { break }
  #expect(player.checkingFavorites && player.state == .playing && player.positionMs == 12_000)
  var edit: QueueEdit?
  switch action {
  case "pause": player.pause()
  case "stop": player.stop()
  case "seek": player.userSeek(18_765)
  case "edit": edit = player.clearUpcoming(at: try #require(player.queueAnchor))
  case "replace": player.play(rig.whole)
  default: await player.shutDown()
  }
  gate.continuation.finish()
  await job.value
  await rig.finishFavoriteStep()
  #expect(!player.checkingFavorites && player.favoriteIssue == nil)
  #expect(player.queue.isEmpty && player.preceding.isEmpty)
  switch action {
  case "pause":
    #expect(player.state == .paused && player.moreFavorites && player.current?.id == rig.episodes[0].id)
  case "seek":
    #expect(player.positionMs == 18_765 && player.moreFavorites && player.current?.id == rig.episodes[0].id)
  case "edit":
    #expect(!player.moreFavorites && !player.canNext)
    player.undoQueueEdit(try #require(edit))
    #expect(player.moreFavorites && player.canNext && player.current?.id == rig.episodes[0].id)
  case "replace":
    #expect(player.state == .playing && player.current?.id == rig.whole.id && player.favoriteSource == nil)
  default:
    #expect(player.current == nil && !player.hasSession && !player.moreFavorites)
  }
  await player.shutDown()
}

@Test @MainActor func favoriteQueuePreviousAndExplicitSelectionRecheckEvenWithinTheSameAlbum() async throws {
  let rig = try PlaybackRig(favorites: { book, path, count in
    #expect(!path.hasSuffix("/track-favorites"))
    return try book.membership(count == 3 ? [book.first] : nil)
  })
  defer { rig.clean() }
  let player = rig.player
  try await rig.playShelf(startOn: 2, visible: [1, 2], later: false)
  #expect(player.current?.id == rig.episodes[1].id && player.preceding.map(\.id) == [rig.episodes[0].id])
  rig.output.control?(.previous)
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[0].id && player.queue.map(\.id) == [rig.episodes[1].id])
  player.selectEntry(rig.episodes[1].id)
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[0].id && player.state == .playing)
  #expect(player.favoriteIssue == ReaderError.message(FavoriteStart.missing))
  player.selectEntry(rig.episodes[1].id)
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[1].id && player.state == .playing && player.favoriteIssue == nil)
  #expect(await rig.requests.count("/api/v1/me/track-favorites/\(rig.edition.item)") == 4)
  #expect(await rig.requests.count("/api/v1/playback/sessions") == 1)
  await player.shutDown()
}

@Test(arguments: ["pause", "unplug", "call"]) @MainActor
func anObsoleteFirstFavoriteCannotOverridePauseOrInterruptionDuringLookup(_ event: String) async throws {
  let started = AsyncStream<Void>.makeStream()
  let gate = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(favorites: { book, _, _ in
    started.continuation.finish()
    for await _ in gate.stream { break }
    return try book.membership([book.second])
  })
  defer { gate.continuation.finish(); rig.clean() }
  let player = rig.player
  let opening = Task { try await rig.playShelf(startOn: 0, visible: [1, 2], later: false) }
  for await _ in started.stream { break }
  rig.output.control?(event == "pause" ? .pause : event == "unplug" ? .unplug : .interrupt)
  gate.continuation.finish()
  try await opening.value
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[1].id && player.state == .paused)
  #expect(!player.wantsPlayback && rig.output.playRates.isEmpty)
  #expect(player.interruptionResume == (event == "call"))
  rig.output.control?(.interruptionEnded(resume: true))
  #expect(player.wantsPlayback == (event == "call"))
  await player.shutDown()
}

@Test(arguments: [true, false]) @MainActor
func aChangedTimelineNeverRedirectsAnExplicitFavoriteOrLeavesASpinner(_ exact: Bool) async throws {
  let rig = try PlaybackRig(favorites: { book, path, _ in
    if path.hasSuffix("/track-favorites") { return Response(200, data: shelfPage([book.row(1, valid: false)])) }
    return try book.membership()
  })
  defer { rig.clean() }
  let invalid = rig.edition.row(1).replacingOccurrences(of: "\"offset_ms\":0", with: "\"offset_ms\":1222")
  let page = try shelf(exact ? [invalid, rig.edition.row(2)] : [invalid], next: "more")
  let player = rig.player
  let start = try await player.api.favoriteStart(album: nil, visible: page, selected: exact ? rig.episodes[0].id : nil)
  player.play(start.current, then: start.following, precededBy: start.earlier, favorites: start.source)
  await player.operation?.value
  await rig.finishFavoriteStep()
  #expect(!player.wantsPlayback && !player.checkingFavorites && player.preparation == nil)
  #expect(rig.output.playRates.isEmpty && !player.hasSession)
  if exact {
    #expect(player.current?.id == rig.episodes[0].id && player.queue.count == 1)
    #expect(await rig.requests.count("/api/v1/me/track-favorites") == 0)
  }
  if case .failed = player.state {} else { Issue.record("A stale opening cannot remain in the loading state") }
  await player.shutDown()
}

@Test(arguments: ["manual", "ended", "timer", "previous"]) @MainActor
func disappearingFavoritesLeaveNoDeadQueueOrPendingTimer(_ event: String) async throws {
  let rig = try PlaybackRig(favorites: { book, path, count in
    if path.hasSuffix("/track-favorites") { return Response(200, data: shelfPage([book.row(1), book.row(2)])) }
    return try book.membership(count == 1 ? nil : [])
  })
  defer { rig.clean() }
  let player = rig.player
  if event == "previous" {
    try await rig.playShelf(startOn: 2, visible: [1, 2], later: false)
    rig.output.tick(8_100)
    player.previous()
  } else {
    try await rig.playShelf()
    if event != "ended" { player.setSleep(chapters: 3) }
    if event == "manual" {
      rig.output.tick(12_345)
      player.next()
    } else {
      rig.output.tick(60_000)
    }
  }
  await rig.finishFavoriteStep()
  #expect(!player.checkingFavorites && !player.moreFavorites && !player.hasSequence)
  #expect(player.queue.isEmpty && player.preceding.isEmpty)
  switch event {
  case "previous":
    #expect(player.state == .playing && player.positionMs == 68_100)
    #expect(player.notice?.contains("前面") == true && player.current?.id == rig.episodes[1].id)
  case "manual":
    #expect(player.current?.id == rig.episodes[0].id && player.state == .playing)
    #expect(player.positionMs == 12_345 && player.sleep == .episodes(1))
    rig.output.tick(60_000)
    #expect(player.sleep == nil && player.state == .paused)
  case "timer":
    #expect(player.state == .paused && !player.wantsPlayback && player.sleep == nil)
    #expect(player.positionMs == 60_000 && player.current?.id == rig.episodes[0].id)
  default:
    #expect(player.state == .idle && player.current == nil && player.savedQueue == nil)
  }
  let saved = try SavedPlaybackQueue.read(from: rig.files)
  #expect(saved == player.savedQueue && saved?.following.isEmpty != false && saved?.preceding == nil)
  await player.shutDown()
}

@Test @MainActor func shortenTimerDuringFavoritePageReadHonorsThePendingStop() async throws {
  let gate = AsyncStream<Void>.makeStream()
  let started = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(favorites: { book, path, _ in
    if path.hasSuffix("/track-favorites") {
      started.continuation.finish()
      for await _ in gate.stream { break }
      return Response(200, data: shelfPage([book.row(2)]))
    }
    return try book.membership()
  })
  defer { rig.clean(); gate.continuation.finish() }
  let player = rig.player
  try await rig.playShelf()
  player.setSleep(chapters: 3)
  rig.output.tick(60_000)
  for await _ in started.stream { break }
  player.setSleep(chapters: 1)
  gate.continuation.finish()
  await rig.finishFavoriteStep()
  #expect(player.state == .paused && player.resumeAtChapter && player.sleep == nil)
  #expect(player.current?.id == rig.episodes[0].id && player.queue.first?.id == rig.episodes[1].id)
  #expect(player.savedQueue?.current.id == rig.episodes[1].id)
  player.resume()
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[1].id && player.state == .playing)
  await player.shutDown()
}

@Test(arguments: ["clear", "replace", "undo", "replaceAndPause", "clearWithRemoval"]) @MainActor
func manualQueueWhileCheckingFirstFavorite(_ mutation: String) async throws {
  let started = AsyncStream<Void>.makeStream()
  let release = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(favorites: { book, path, count in
    if path.hasSuffix("/track-favorites") { return Response(200, data: shelfPage([book.row(2)])) }
    if count == 1 {
      started.continuation.finish()
      for await _ in release.stream { break }
    }
    return try book.membership(mutation == "clearWithRemoval" ? [book.second] : nil)
  })
  defer { rig.clean(); release.continuation.finish() }
  let player = rig.player
  let task = Task { try await rig.playShelf(startOn: 0, visible: [1, 2], later: true) }
  for await _ in started.stream { break }
  let before = try #require(player.queueAnchor)
  let edit = try #require(player.clearUpcoming(at: before))
  if mutation == "undo" { player.undoQueueEdit(edit) }
  let extra = PlayRequest(ReaderID(), title: "临时追加的专辑")
  if mutation.hasPrefix("replace") {
    let point = try #require(player.queueAnchor)
    let added = try player.enqueue([extra], placement: .end, at: point)
    try #require(added == 1)
    if mutation == "replaceAndPause" { player.pause() }
  }
  release.continuation.finish()
  try await task.value
  await rig.finishFavoriteStep()
  #expect(player.current?.id == rig.episodes[0].id)
  switch mutation {
  case "clearWithRemoval":
    #expect(player.state == .failed(ReaderError.message(FavoriteStart.missing)) && !player.wantsPlayback)
  case "undo":
    #expect(player.moreFavorites && player.state == .playing && player.queue.map(\.id) == [rig.episodes[1].id])
  case "replace", "replaceAndPause":
    #expect(player.queue == [extra] && !player.moreFavorites && player.wantsPlayback == (mutation == "replace"))
  default:
    #expect(player.queue.isEmpty && !player.moreFavorites && player.state == .playing)
  }
  #expect(!player.checkingFavorites)
  await player.shutDown()
}
