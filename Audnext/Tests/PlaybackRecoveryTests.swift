import Foundation
import Testing

@testable import AudnextCore

@Test @MainActor func pauseThenSeekDuringReservationDoesNotRestartPlayback() async throws {
  let started = AsyncStream<Void>.makeStream()
  let release = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(beforeFirstReservation: {
    started.continuation.yield()
    for await _ in release.stream { break }
  })
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole, then: [PlayRequest(ReaderID(), title: "下一本")])
  for await _ in started.stream { break }
  #expect(player.opening && player.timeline != nil && !player.hasSession)
  player.setSleep(chapters: 1)
  player.pause()
  player.seek(12_345)
  player.seek(16_543)
  release.continuation.finish()
  await player.operation?.value
  #expect(!player.wantsPlayback && player.state == .paused)
  #expect(player.positionMs == 16_543 && player.queue.count == 1)
  #expect(rig.output.playRates.isEmpty)
  #expect(player.sleep == .chapter(25_000))
  player.resume()
  await player.operation?.value
  #expect(player.positionMs == 16_543 && player.state == .playing)
  #expect(rig.output.limit == 25_000)
  await player.shutDown()
}

@Test @MainActor func failedTrackCanBePositionedBeforeExplicitRetry() async throws {
  let rig = try PlaybackRig(firstOpenDenied: true)
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  guard case .failed = player.state else { Issue.record("Reservation should fail"); return }
  player.seek(33_654)
  await player.operation?.value
  #expect(rig.output.playRates.isEmpty)
  #expect(player.positionMs == 33_654 && !player.wantsPlayback)
  player.resume()
  await player.operation?.value
  #expect(rig.output.mediaMs == 33_654 && player.state == .playing)
  await player.shutDown()
}

@Test @MainActor func bufferingSpeedReachesTheEngineEvenBeforeTheFirstTick() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  rig.output.startsImmediately = false
  player.play(rig.whole)
  await player.operation?.value
  let id = try #require(rig.output.current)
  #expect(player.state == .buffering && rig.output.playRates == [1])
  player.setSpeed(1.75)
  #expect(rig.output.playRates.last == 1.75)
  rig.output.event?(id, .playing)
  #expect(player.state == .playing && rig.output.info?.speed == 1.75)
  player.pause()
  let calls = rig.output.playRates.count
  player.setSpeed(1.35)
  #expect(rig.output.playRates.count == calls)
  player.resume()
  #expect(rig.output.playRates.last == 1.35)
  await player.shutDown()
}

@Test @MainActor func repeatedBufferReportsCannotKeepAFrozenOutputAlive() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  rig.output.startsImmediately = false
  player.play(rig.whole)
  await player.operation?.value
  let id = try #require(rig.output.current)
  let deadline = try #require(player.stallDeadline)
  for _ in 0..<5 { player.receive(.buffering, id: id) }
  #expect(player.stallDeadline == deadline)
  #expect(player.checkStall(id, at: deadline.advanced(by: .seconds(-1))) == deadline)
  player.networkAvailable = false
  #expect(player.checkStall(id, at: deadline) == nil)
  #expect(player.waitingForConnection && player.outputId == nil && player.wantsPlayback)
  #expect(rig.output.pauses == 1)
  player.pause()
  player.networkAvailable = true
  player.reconnect()
  #expect(player.state == .paused && rig.output.current == nil)
  await player.shutDown()
}

@Test @MainActor func stallDeadlineTracksMediaMovementAcrossDuplicateSystemEvents() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  let id = try #require(rig.output.current)
  let first = try #require(player.stallDeadline)
  rig.output.tick(360)
  let advanced = try #require(player.stallDeadline)
  #expect(advanced >= first)
  rig.output.event?(id, .playing)
  rig.output.event?(id, .buffering)
  rig.output.event?(id, .playing)
  #expect(player.stallDeadline == advanced)
  player.seek(4_500)
  #expect(player.checkStall(id, at: advanced.advanced(by: .seconds(30))) == nil)
  #expect(player.state == .playing && rig.output.mediaMs == 4_500)
  let next = try #require(rig.output.current)
  player.pause()
  #expect(player.stallDeadline == nil)
  #expect(player.checkStall(next, at: advanced.advanced(by: .seconds(30))) == nil)
  #expect(player.state == .paused && player.recoveryCount == 0)
  await player.shutDown()
}

@Test @MainActor func stalledNotificationRecoversOnlyWhenMediaReallyAdvances() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(125)
  let id = try #require(rig.output.current)
  rig.output.event?(id, .buffering)
  rig.output.tick(125)
  #expect(player.state == .buffering)
  rig.output.tick(500)
  #expect(player.state == .playing && player.positionMs == 500)
  player.pause()
  rig.output.tick(800)
  #expect(player.state == .paused && player.positionMs == 500)
  await player.shutDown()
}

@Test @MainActor func repeatedSeeksUndoAsOneActionWithoutPlayingOrCancellingTimers() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(3_041)
  player.pause()
  player.setSleep(chapters: 2)
  let start = ContinuousClock.now
  player.userSeek(18_041, now: start)
  let stale = try #require(player.returnPoint)
  player.userSeek(33_041, now: start.advanced(by: .seconds(1)))
  let back = try #require(player.returnPoint)
  #expect(back.point.bookMs == 3_041)
  player.undoSeek(stale)
  #expect(player.positionMs == 33_041 && player.returnPoint == back)
  player.undoSeek(back, now: start.advanced(by: .seconds(4)))
  #expect(player.state == .paused && player.positionMs == 3_041)
  #expect(player.returnPoint == nil && player.sleep == .chapter(60_000))
  #expect(player.pausedSeek?.bookMs == 3_041)
  player.resume()
  #expect(rig.output.mediaMs == 3_041 && player.state == .playing)
  await player.shutDown()
}

@Test @MainActor func expiredOrReplacedSelectionRejectsAnOldReturnButton() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  player.handle(.move(15_000))
  let expired = try #require(player.returnPoint)
  player.undoSeek(expired, now: expired.expires)
  #expect(player.positionMs == 15_000 && player.returnPoint == nil)
  player.handle(.seek(38_000))
  let old = try #require(player.returnPoint)
  player.next()
  await player.operation?.value
  player.undoSeek(old)
  #expect(player.current?.selection == rig.episodes[1].selection)
  #expect(player.returnPoint == nil && player.positionMs == 60_000)
  player.handle(.seek(15_700))
  let recent = try #require(player.returnPoint)
  player.undoSeek(recent)
  #expect(player.positionMs == 60_000 && player.state == .playing)
  await player.shutDown()
}

@Test @MainActor func independentSkipsRespectLegacyValuesAndDoNotChangeChapterButtons() async throws {
  let rig = try PlaybackRig()
  let name = ReaderID().description
  let store = try #require(UserDefaults(suiteName: name))
  defer { rig.clean(); store.removePersistentDomain(forName: name) }
  store.set(30_000, forKey: "user.step")
  let settings = ReaderSettings(scope: "user", store: store)
  #expect(settings.step == 30_000 && settings.backStep == 30_000)
  #expect(settings.resumeOnOpen && !settings.showSeekUndo && !settings.remoteSkips && !settings.quickBookmark)
  settings.backOverride = 5000
  settings.remoteSkips = true
  settings.resumeOnOpen = false
  settings.quickBookmark = true
  let player = rig.player
  player.settings = ReaderSettings(scope: "user", store: store)
  player.seekStep = settings.step
  player.play(rig.whole)
  await player.operation?.value
  #expect(rig.output.info?.backStep == 5000 && rig.output.info?.seekStep == 30_000)
  #expect(player.settings?.resumeOnOpen == false && player.settings?.quickBookmark == true)
  rig.output.control?(.next)
  #expect(player.positionMs == 30_000 && player.chapter?.title == "二")
  rig.output.control?(.previous)
  #expect(player.positionMs == 25_000 && player.chapter?.title == "二")
  player.next()
  await player.operation?.value
  #expect(player.positionMs == 60_000 && !player.canNext && rig.output.info?.hasNext == true)
  player.settings?.remoteSkips = false
  player.publish()
  #expect(rig.output.info?.hasNext == false)
  rig.output.control?(.previous)
  await player.operation?.value
  #expect(player.positionMs == 25_000)
  let other = ReaderSettings(scope: "other", store: store)
  #expect(other.backStep == 15_000 && !other.quickBookmark)
  await player.shutDown()
}

@Test @MainActor func quickBookmarkSurvivesOfflineRestartAndIgnoresDuplicateHolds() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let downloads = try Downloads(api: player.api, files: rig.files, sessions: player.sessions, progress: player.progress)
  downloads.connectivity(false, permitsDownloads: true)
  let box = try BookmarkOutbox(api: player.api, files: rig.files, downloads: downloads)
  let book = try await player.api.book(rig.edition.item)
  let now = ContinuousClock.now
  let point = rig.layout.position(at: 24_225)
  #expect(try box.quick(book: book, point: point, now: now))
  #expect(try !box.quick(book: book, point: rig.layout.position(at: 24_800), now: now.advanced(by: .seconds(1))))
  #expect(try box.quick(book: book, point: rig.layout.position(at: 68_000), now: now.advanced(by: .seconds(1))))
  #expect(box.pending.count == 2 && box.pending.last?.point == point)
  #expect(box.pending.last?.text.contains("一") == true)
  box.stop()
  let restored = try BookmarkOutbox(api: player.api, files: rig.files, downloads: downloads)
  #expect(Set(restored.pending.map(\.id)) == Set(box.pending.map(\.id)))
  #expect(throws: ReaderError.mediaChanged) {
    try restored.quick(
      book: book,
      point: Position(mediaVersionId: ReaderID(), trackId: point.trackId, trackMs: 24_225, bookMs: 24_225)
    )
  }
  #expect(restored.pending.count == 2)
  await player.shutDown()
}

@Test @MainActor func systemBookmarksRequireConsentAndRejectStaleMediaCommands() async throws {
  let rig = try PlaybackRig()
  let name = ReaderID().description
  let store = try #require(UserDefaults(suiteName: name))
  defer { rig.clean(); store.removePersistentDomain(forName: name) }
  let player = rig.player
  player.settings = ReaderSettings(scope: "reader", store: store)
  var saved: [Position] = []
  player.addSystemBookmark = { [weak player] in
    if let player { saved.append(rig.layout.position(at: player.displayedMs)) }
  }
  defer { player.addSystemBookmark = nil }
  player.play(rig.whole)
  await player.operation?.value
  #expect(rig.output.info?.bookmarkTarget == nil)
  player.settings?.systemBookmarks = true
  player.publish()
  let first = try #require(rig.output.info?.bookmarkTarget)
  rig.output.tick(3_875)
  rig.output.control?(.bookmark(first))
  #expect(saved == [rig.layout.position(at: 3_875)])
  player.privateLockScreen = true
  #expect(rig.output.info?.bookmarkTarget == nil)
  rig.output.control?(.bookmark(first))
  player.privateLockScreen = false
  player.seek(61_234)
  await player.operation?.value
  player.pause()
  let next = try #require(rig.output.info?.bookmarkTarget)
  #expect(next.track == rig.edition.second && first != next)
  rig.output.control?(.bookmark(first))
  rig.output.control?(.bookmark(next))
  #expect(saved.count == 2 && saved.last?.bookMs == 61_234 && !player.wantsPlayback)
  player.settings?.systemBookmarks = false
  rig.output.control?(.bookmark(next))
  player.settings = ReaderSettings(scope: "other", store: store)
  rig.output.control?(.bookmark(next))
  #expect(saved.count == 2)
  await player.shutDown()
  #expect(player.systemBookmarkTarget == nil)
}

@Test(arguments: ["recover", "paused", "latePause", "revoked", "broken", "decoding", "repeatFailure"])
@MainActor func transientLocalPlaybackFailureReopensOneVerifiedFileWithoutNetwork(scenario: String) async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
  let layout = copy.manifest.timeline
  let stub = Stub { request, _ in
    let index = try #require(copy.manifest.files.firstIndex { $0.url == request.url?.path })
    let file = copy.manifest.files[index]
    return Response(206, data: Data([UInt8(index + 1)]), etag: file.etag, contentRange: "bytes 0-0/1")
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  try files.save(copy, as: copy.file)
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  try await downloads.audio.transfer(copy.manifest, api: api) { _ in }
  downloads.connectivity(false, permitsDownloads: true)
  progress.connected = false
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
  player.networkAvailable = false
  player.restoreQueue(from: files)
  let entries = layout.tracks.map {
    PlayRequest(edition.item, title: "海岸", selection: TrackSelection(version: copy.id, track: $0), download: copy.id)
  }
  player.play(entries[0], then: [entries[1]])
  await player.operation?.value
  player.setSpeed(1.75)
  player.setSleep(chapters: 1)
  let timer = player.sleep
  let old = try #require(output.current)
  output.tick(13_456)
  let reads = await downloads.audio.verificationReads
  if scenario == "paused" { player.pause() }
  if scenario == "broken" {
    let file = try await downloads.file(edition.version, track: layout.tracks[0])
    try Data([77]).write(to: file, options: .atomic)
  }
  if scenario == "recover" {
    let deadline = try #require(player.stallDeadline)
    #expect(player.checkStall(old, at: deadline) == nil)
  } else {
    output.event?(old, .failed(scenario == "decoding" ? .decoding : .transport))
  }
  if scenario == "latePause" { player.pause() }
  if scenario == "revoked" { downloads.observePermissions(try Wire.decode(from: edition.detail)) }
  await player.operation?.value
  output.event?(old, .ended)
  if ["decoding", "revoked", "broken"].contains(scenario) {
    guard case .failed(let message) = player.state else { Issue.record("Invalid audio resumed"); return }
    #expect(output.loads == 1 && !player.wantsPlayback)
    if scenario == "revoked" { #expect(message == ReaderError.message(ReaderError.downloadDenied)) }
    if scenario == "broken" { #expect(downloads.books[edition.version]?.damagedTracks == [1]) }
  } else {
    if scenario == "paused" || scenario == "latePause" {
      #expect(player.state == .paused && !player.wantsPlayback && player.positionMs == 13_456)
      player.resume()
      await player.operation?.value
    }
    #expect(player.state == .playing && player.positionMs == 13_456 && output.mediaMs == 13_456)
    #expect(player.queue == [entries[1]] && player.sleep == timer && output.playRates.last == 1.75)
    #expect(await downloads.audio.verificationReads == reads)
    #expect(output.loads == 2 && player.offline?.version == edition.version)
    if scenario == "repeatFailure", let again = output.current {
      output.event?(again, .failed(.transport))
      await player.operation?.value
      guard case .failed = player.state else { Issue.record("Unbounded local retries"); return }
      #expect(output.loads == 2 && !player.wantsPlayback)
    }
    if scenario == "recover" {
      output.tick(18_457)
      #expect(player.recoveryCount == 0)
    }
  }
  #expect(await stub.all().count == 2)
  await player.shutDown()
  await downloads.shutdown()
}
