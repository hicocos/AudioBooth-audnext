import Foundation
import Testing

@testable import AudnextCore

/// A seek changes the target position, never the lease's initial cursor.
private actor RigSession {
  private(set) var start: Int64 = 0
  func reserve(at point: Int64) { start = point }
}

/// Two tracks with three embedded chapters. The first boundary is inside
/// the first file. Simulated media time and system controls are independent.
@MainActor
struct PlaybackRig {
  let edition: Edition
  let requests: Stub
  let files: DeviceFiles
  let output = OutputStub()
  let player: ReaderPlayer
  let layout: Timeline
  var whole: PlayRequest { PlayRequest(edition.item, title: "海岸") }
  var episodes: [PlayRequest] {
    layout.tracks.map {
      PlayRequest(edition.item, title: "海岸", selection: TrackSelection(version: edition.version, track: $0))
    }
  }

  init(
    progressRead: (@Sendable (Edition) async throws -> ReadingProgress)? = nil,
    firstOpenDenied: Bool = false,
    beforeFirstReservation: (@Sendable () async -> Void)? = nil,
    favorites: (@Sendable (Edition, String, Int) async throws -> Response)? = nil
  ) throws {
    let book = Edition()
    let chapterList = """
      "chapters":[
      {"chapter_id":"\(ReaderID())","title":"一","start_ms":0,"end_ms":25000},
      {"chapter_id":"\(ReaderID())","title":"二","start_ms":25000,"end_ms":60000},
      {"chapter_id":"\(ReaderID())","title":"三","start_ms":60000,"end_ms":150000}]
      """
    @Sendable func withChapters(_ data: Data) -> Data {
      Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""chapters":[]"#, with: chapterList).utf8)
    }
    let session = RigSession()
    let stub = Stub { request, count in
      let path = request.url?.path ?? ""
      if path.contains("/track-favorites"), let favorites { return try await favorites(book, path, count) }
      if path.hasSuffix("/\(book.item)") { return Response(200, data: withChapters(book.detail)) }
      if path.hasSuffix("/skip-settings") { return Response(404) }
      if path.hasSuffix("/progress"), let progressRead {
        return Response(200, data: try Wire.encode(await progressRead(book)))
      }
      if path.hasSuffix("/cancel-creation") { return Response(204) }
      if path.hasSuffix("/sessions") {
        if count == 1 { await beforeFirstReservation?() }
        if firstOpenDenied && count == 1 { return Response(429) }
        struct Creation: Decodable { let startPosition: Position? }
        let start: Creation = try Wire.decode(from: #require(request.httpBody))
        let ms = start.startPosition?.bookMs ?? (firstOpenDenied ? 62_000 : 0)
        await session.reserve(at: ms)
        return Response(201, data: withChapters(book.playback(at: ms, start: ms)))
      }
      if path.hasSuffix("/playback") {
        struct Target: Decodable { let position: Position }
        let target: Target = try Wire.decode(from: #require(request.httpBody))
        return Response(200, data: withChapters(book.playback(at: target.position.bookMs, start: await session.start)))
      }
      if path.hasSuffix("/close") {
        return Response(200, data: Data(book.lease("closed", start: await session.start).utf8))
      }
      if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
      throw ReaderError.invalidResponse
    }
    edition = book
    requests = stub
    let api = try Fixture.client(stub)
    let storage = try deviceFiles(api)
    files = storage
    layout = try Wire.decode(from: withChapters(Data(book.layout.utf8)))
    player = try ReaderPlayer(
      api: api,
      sessions: PlaybackSessions(api: api, files: storage),
      progress: ProgressQueue(api: api, files: storage),
      output: output
    )
    player.restoreQueue(from: storage)
  }

  func clean() {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
}

@Test @MainActor func sleepInsideAnAssetAndManualNextDoNotSkipAnotherChapter() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  let first = try #require(rig.output.current)
  player.setSleep(chapters: 1)
  #expect(rig.output.limit == 25_000)
  player.cancelSleep()
  #expect(rig.output.limit == nil)
  player.setSleep(chapters: 1)
  rig.output.tick(24_990)
  rig.output.event?(first, .ended)
  #expect(player.state == .paused && player.positionMs == 25_000)
  #expect(rig.output.info?.chapter == "一" && rig.output.info?.hasNext == true)
  #expect(player.nextPosition == 25_000)
  rig.output.control?(.next)
  await player.operation?.value
  #expect(player.chapter?.title == "二" && player.positionMs == 25_000)
  #expect(!player.resumeAtChapter && !player.wantsPlayback)
  rig.output.control?(.play)
  #expect(player.state == .playing && rig.output.mediaMs == 25_000)
  await player.shutDown()
}

@Test @MainActor func readerShutdownPersistsBothSidesOfTheSelectedList() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let episodes = rig.episodes
  let after = PlayRequest(ReaderID(), title: "星海")
  player.play(episodes[1], then: [after], precededBy: [episodes[0]])
  await player.operation?.value
  rig.output.tick(4_605)
  await player.shutDown()
  let saved: SavedPlaybackQueue = try #require(try rig.files.load(SavedPlaybackQueue.file))
  #expect(saved.current.position == rig.layout.position(at: 64_605))
  #expect(saved.preceding == [episodes[0]] && saved.following == [after])
  #expect(rig.output.info == nil && player.state == .idle)
  let next = ReaderPlayer(api: player.api, sessions: player.sessions, progress: player.progress, output: OutputStub())
  next.restoreQueue(from: rig.files)
  await next.shutDown()
  #expect(next.savedQueue == saved)
  next.stop()
  await next.operation?.value
  #expect(try rig.files.load(SavedPlaybackQueue.file) as SavedPlaybackQueue? == nil)
}

@Test @MainActor func manualPauseAndUnplugCancelInterruptedResume() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  rig.output.control?(.interrupt)
  rig.output.control?(.interrupt)
  rig.output.control?(.interruptionEnded(resume: true))
  #expect(player.state == .playing)
  for action in [SystemControl.unplug, .pause] {
    rig.output.control?(.interrupt)
    rig.output.control?(action)
    rig.output.control?(.interruptionEnded(resume: true))
    #expect(player.state == .paused && !player.wantsPlayback)
    rig.output.control?(.play)
  }
  rig.output.control?(.interrupt)
  rig.output.control?(.interruptionEnded(resume: false))
  #expect(player.state == .paused && !player.interruptionResume)
  await player.shutDown()
}

@Test @MainActor func pausedSeekSurvivesSlotReleaseAndKeepsChapterTimer() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  player.setSleep(chapters: 1)
  player.pause()
  player.releasePausedSession()
  await player.operation?.value
  #expect(!player.hasSession && player.state == .paused)
  player.seek(12_500)
  #expect(!player.hasSession && player.pausedSeek?.bookMs == 12_500)
  player.resume()
  await player.operation?.value
  #expect(player.state == .playing && rig.output.mediaMs == 12_500)
  #expect(rig.output.limit == 25_000)
  await player.shutDown()
}

@Test @MainActor func thousandEntryQueueStoresOnlyTheCursorAndRejectsStalePositions() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let entries = rig.episodes
  let rest = (3...1_000).map { PlayRequest(ReaderID(), title: "第 \($0) 本") }
  let list = rig.files.folder.appendingPathComponent(SavedPlaybackQueue.file)
  let point = rig.files.folder.appendingPathComponent("listening-cursor.json")
  player.play(entries[0], then: [entries[1]] + rest)
  await player.operation?.value
  let initial = try Data(contentsOf: list)
  for index in 1...12 { player.seek(1_110 * Int64(index)) }
  player.next()
  await player.operation?.value
  rig.output.tick(17_123)
  player.pause()
  let cursor = try Data(contentsOf: point)
  #expect(cursor.count < 1024 && initial.count > 64_000)
  #expect(try Data(contentsOf: list) == initial)
  let cold = ReaderPlayer(api: player.api, sessions: player.sessions, progress: player.progress, output: OutputStub())
  cold.restoreQueue(from: rig.files)
  #expect(cold.savedQueue?.current.position == rig.layout.position(at: 77_123))
  #expect(cold.savedQueue?.preceding == [entries[0]] && cold.savedQueue?.following == rest)
  player.play(entries[0], then: [entries[1]] + rest.reversed())
  await player.operation?.value
  #expect(try Data(contentsOf: list) != initial)
  try cursor.write(to: point)
  cold.restoreQueue(from: rig.files)
  #expect(cold.savedQueue?.current.id == entries[0].id)
  #expect(cold.savedQueue?.following.last == rest.first)
  try Data("partial".utf8).write(to: point)
  cold.restoreQueue(from: rig.files)
  #expect(cold.savedQueue?.current.id == entries[0].id && cold.savedQueue?.following.count == 999)
  player.stop()
  await player.shutDown()
  #expect(!FileManager.default.fileExists(atPath: point.path))
  #expect(!FileManager.default.fileExists(atPath: list.path))
}

@Test @MainActor func systemTimeAdvancesWithoutReplacingUnchangedMetadata() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  player.setSpeed(1.5)
  let now = ContinuousClock.now
  var clock = NowPlayingClock()
  var anchors = 0
  for second in 0...14 {
    rig.output.tick(Int64(second) * 1500)
    let info = try #require(rig.output.info)
    if clock.shouldUpdate(info, at: now.advanced(by: .seconds(second))) { anchors += 1 }
  }
  #expect(anchors == 1)
  let later = now.advanced(by: .seconds(15))
  func updated(after seconds: Int = 0) throws -> Bool {
    let info = try #require(rig.output.info)
    return clock.shouldUpdate(info, at: later.advanced(by: .seconds(seconds)))
  }
  rig.output.tick(22_500)
  #expect(try updated())
  rig.output.tick(22_562)
  #expect(player.clockMs == 22_500 && player.positionMs == 22_562)
  rig.output.tick(25_000)
  #expect(player.chapter?.title == "二")
  #expect(try updated())
  player.pause()
  #expect(try updated())
  #expect(try !updated(after: 60))
  player.seek(6_123)
  #expect(try updated())
  player.privateLockScreen = true
  #expect(try updated())
  await player.shutDown()
}

@Test @MainActor func systemArtworkFollowsConnectivityAndPrivacyWithoutChangingTheTrack() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  let cover = try #require(Cover(path: "/api/v1/media/\(rig.edition.version)/covers/\(ReaderID())"))
  var object = try #require(try JSONSerialization.jsonObject(with: rig.edition.detail) as? [String: Any])
  object["cover"] = try JSONSerialization.jsonObject(with: Wire.encode(cover))
  player.book = try Wire.decode(from: JSONSerialization.data(withJSONObject: object))
  player.publish()
  let starting = try #require(rig.output.info)
  #expect(starting.cover == cover && starting.online)
  player.networkAvailable = false
  #expect(rig.output.info?.cover == cover && rig.output.info?.online == false)
  player.privateLockScreen = true
  player.networkAvailable = true
  let hidden = try #require(rig.output.info)
  #expect(hidden.title == "Audnext" && hidden.cover == nil && hidden.chapter == nil && hidden.author == "")
  #expect(hidden.favoriteTarget == nil && hidden.queueCount == 1 && hidden.online)
  player.privateLockScreen = false
  #expect(rig.output.info?.cover == cover && rig.output.info?.selection == starting.selection)
  #expect(rig.output.loads == 1 && player.state == .playing)
  await player.shutDown()
  #expect(rig.output.info == nil)
}

@Test @MainActor func selectionEndNeverReportsAnUnheardTrack() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.progress.connected = false
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  player.setSleep(chapters: 1)
  rig.output.tick(59_999)
  player.checkpoint()
  rig.output.tick(60_000)
  let branch = try #require(player.progress.branches[rig.edition.branch])
  #expect(player.positionMs == 60_000 && player.displayedMs == 59_999)
  #expect(branch.last.bookMs == 59_999)
  #expect(branch.events.allSatisfy { $0.position.trackId == rig.edition.first })
  #expect(player.progress.problems.isEmpty)
  player.resume()
  await player.operation?.value
  rig.output.tick(1_000)
  player.pause()
  let continued = try #require(player.progress.branches[rig.edition.branch])
  let firstOnNewTrack = try #require(continued.events.first { $0.position.trackId == rig.edition.second })
  #expect(firstOnNewTrack.action == .seek && firstOnNewTrack.position.trackMs == 0)
  #expect(continued.last.trackId == rig.edition.second && continued.last.trackMs == 1_000)
  await player.shutDown()
}

@Test @MainActor func sleepExtensionsPreserveTheOriginAndFadeOnlyThisPlayer() async throws {
  let rig = try PlaybackRig()
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  let settings = ReaderSettings(scope: "sleep", store: defaults)
  settings.fadeSeconds = 10
  player.settings = settings
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(2_000)
  player.setSleep(minutes: 8)
  let start = try #require(player.sleepOrigin)
  let before = try #require(player.sleepDeadline)
  #expect(abs(player.sleepGain(now: before.advanced(by: .seconds(-3))) - 0.3) < 0.001)
  player.extendSleep(minutes: 15)
  let after = try #require(player.sleepDeadline)
  #expect(before.duration(to: after) == .seconds(900))
  #expect(player.sleepOrigin == start && settings.lastTimerMinutes == 8)
  player.finishChapter = true
  #expect(player.sleepGain(now: after.advanced(by: .seconds(-3))) == 1)
  rig.output.tick(5_000)
  player.timerExpired()
  #expect(player.sleep == .chapter(25_000) && player.sleepOrigin == start)
  player.setSpeed(2)
  rig.output.tick(15_000)
  #expect(abs(rig.output.gain - 0.5) < 0.001)
  player.extendSleepByOne()
  #expect(rig.output.gain == 1 && player.sleep == .chapter(60_000))
  #expect(player.sleepOrigin == start)
  rig.output.tick(58_000)
  #expect(abs(rig.output.gain - 0.1) < 0.001)
  rig.output.tick(60_000)
  #expect(player.sleep == nil && player.state == .paused && rig.output.gain == 1)
  #expect(player.track?.id == rig.edition.first)
  #expect(rig.layout.position(at: player.displayedMs).trackId == rig.edition.first)
  #expect(rig.layout.position(at: player.positionMs).trackId == rig.edition.second)
  #expect(player.bedtime?.start == start && player.bedtime?.stop == 60_000)
  let afterRestart = ReaderPlayer(
    api: player.api,
    sessions: player.sessions,
    progress: player.progress,
    output: OutputStub()
  )
  afterRestart.settings = settings
  afterRestart.loadBedtime(from: rig.files)
  #expect(afterRestart.bedtime?.start.position.bookMs == 2_000)
  settings.rememberBedtime = false
  player.clearBedtime()
  player.setSleep(minutes: 30)
  #expect(player.sleepOrigin == nil)
  player.cancelSleep()
  #expect(try rig.files.load(BedtimeRecord.name) as BedtimeRecord? == nil)
  await player.shutDown()
}

@Test @MainActor func disabledContinuousPlaybackPausesBeforeTheNextSelectedFile() async throws {
  let rig = try PlaybackRig()
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  let settings = ReaderSettings(scope: "one", store: defaults)
  settings.automaticNext = false
  player.settings = settings
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  rig.output.tick(59_000)
  #expect(rig.output.upcoming == nil)
  rig.output.tick(60_000)
  #expect(player.state == .paused && player.resumeAtChapter && rig.output.loads == 1)
  #expect(player.savedQueue?.current.id == rig.episodes[1].id)
  player.resume()
  await player.operation?.value
  #expect(player.state == .playing && player.current?.id == rig.episodes[1].id)
  #expect(rig.output.mediaMs == 0)
  await player.shutDown()
}

@Test func bedtimePositionsAreBoundToTheOriginalEdition() throws {
  let track = Track(trackId: ReaderID(), ordinal: 1, offsetMs: 0, durationMs: 3_600_000, label: "章节")
  let timeline = try Timeline(mediaVersionId: ReaderID(), durationMs: track.durationMs, tracks: [track])
  let origin = BedtimeRecord.Start(
    item: ReaderID(),
    title: "故事",
    position: timeline.position(at: 120_000),
    createdAt: Date()
  )
  let all = [Int64(120_000)..<1_020_000]
  let point = try #require(
    BedtimeRecord(start: origin, item: origin.item, timeline: timeline, at: 1_020_000, heard: all)
  )
  #expect(point.valid && point.earlier.map(\.bookMs) == [720_000, 420_000])
  #expect(BedtimeRecord(start: origin, item: origin.item, timeline: timeline, at: 120_000, heard: []) == nil)
  let another = try #require(
    BedtimeRecord(start: origin, item: ReaderID(), timeline: timeline, at: 1_020_000, heard: all)
  )
  #expect(another.valid && another.earlier.isEmpty && another.stop == nil)
  let skipped = try #require(
    BedtimeRecord(
      start: origin,
      item: origin.item,
      timeline: timeline,
      at: 1_020_000,
      heard: [120_000..<420_000, 720_000..<1_020_000]
    )
  )
  #expect(skipped.valid && skipped.earlier.map(\.bookMs) == [720_000])
  let jumped = try #require(
    BedtimeRecord(
      start: origin,
      item: origin.item,
      timeline: timeline,
      at: 1_020_000,
      heard: [120_000..<150_000, 920_000..<1_020_000]
    )
  )
  #expect(jumped.valid && jumped.earlier.isEmpty && jumped.start == origin)
}

@Test @MainActor func bedtimeRangesMergeContinuousListeningButLeaveSkippedMinutesOut() async throws {
  let rig = try PlaybackRig()
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  player.settings = ReaderSettings(scope: "bedtime", store: defaults)
  player.play(rig.whole)
  await player.operation?.value
  player.setSleep(minutes: 10)
  rig.output.tick(900)
  player.checkpoint()
  rig.output.tick(1800)
  player.seek(60_000)
  await player.operation?.value
  rig.output.tick(1000)
  player.checkpoint()
  #expect(player.bedtimeHeard == [0..<1800, 60_000..<61_000])
  player.extendSleep(minutes: 5)
  #expect(player.bedtimeHeard.count == 2)
  player.cancelSleep()
  #expect(player.bedtimeHeard.isEmpty)
  await player.shutDown()
}

@Test @MainActor func perAlbumRateAndRemoteRateDoNotOverwriteTheDefault() async throws {
  let rig = try PlaybackRig()
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  let settings = ReaderSettings(scope: "a", store: defaults)
  player.settings = settings
  settings.speed = 1.25
  player.play(rig.whole)
  await player.operation?.value
  #expect(player.speed == 1.25)
  player.useAlbumSpeed(true)
  rig.output.control?(.rate(1.75))
  #expect(settings.customSpeed(for: rig.edition.item) == 1.75)
  #expect(player.speed == 1.75 && settings.speed == 1.25)
  player.setSpeed(2, defaultOnly: true)
  #expect(player.speed == 1.75 && settings.speed == 2)
  let restored = ReaderSettings(scope: "a", store: defaults)
  #expect(restored.customSpeed(for: rig.edition.item) == 1.75)
  #expect(ReaderSettings(scope: "b", store: defaults).customSpeed(for: rig.edition.item) == nil)
  player.useAlbumSpeed(false)
  #expect(player.speed == 2 && settings.customSpeed(for: rig.edition.item) == nil)
  await player.shutDown()
}

@Test @MainActor func rewindRespectsShortPausesExactSeeksChaptersAndIntro() async throws {
  let rig = try PlaybackRig()
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  let settings = ReaderSettings(scope: "rewind", store: defaults)
  player.settings = settings
  settings.rewindSeconds = 10
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(13_000)
  player.pause()
  player.resume()
  #expect(player.positionMs == 13_000 && rig.output.seeks == 0)
  player.pause()
  player.pausedSince = .now.advanced(by: .seconds(-31))
  player.resume()
  #expect(player.positionMs == 3_000)
  player.pause()
  player.pausedSince = .now.advanced(by: .seconds(-45))
  player.seek(18_000)
  player.resume()
  #expect(player.positionMs == 18_000)
  player.skip = SkipSettings(itemId: rig.edition.item, revision: 2, introSeconds: 5, outroSeconds: 4)
  #expect(player.initialPosition(0, for: rig.whole) == 5_000)
  #expect(player.initialPosition(32_000, for: rig.whole) == 30_000)
  #expect(player.initialPosition(26_000, for: rig.whole) == 25_000)
  let explicit = rig.whole.resuming(rig.layout.position(at: 25_000))
  #expect(player.initialPosition(25_000, for: explicit) == 25_000)
  #expect(player.initialPosition(30_100, for: rig.episodes[0]) == 30_100)
  await player.shutDown()
}

@Test(arguments: ["whole", "lastSelection", "disabled", "earlyStop"])
@MainActor func onlyTheEndOfAnEntireBookMayScheduleCompletion(scenario: String) async throws {
  let rig = try PlaybackRig()
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  let settings = ReaderSettings(scope: "finish", store: defaults)
  settings.markCompleted = scenario != "disabled"
  player.settings = settings
  player.progress.connected = false
  let request = scenario == "lastSelection" ? rig.episodes[1] : rig.whole
  player.play(request)
  await player.operation?.value
  if scenario == "earlyStop" {
    rig.output.tick(12_000)
    player.stop()
  } else {
    if scenario != "lastSelection" {
      player.seek(61_000)
      await player.operation?.value
    }
    rig.output.tick(90_000)
  }
  await player.operation?.value
  #expect(player.state == .idle)
  #expect(player.progress.pendingFinishes == (scenario == "whole" ? 1 : 0))
  await player.shutDown()
}

@Test(arguments: [false, true]) @MainActor func openingRetryKeepsSitePositionOrExactBookmark(
  explicit: Bool
) async throws {
  let rig = try PlaybackRig(firstOpenDenied: true)
  defer { rig.clean() }
  let player = rig.player
  player.play(explicit ? rig.whole.resuming(rig.layout.position(at: 14_200)) : rig.whole)
  await player.operation?.value
  guard case .failed = player.state else {
    Issue.record("Expected the first reservation to be rejected")
    return
  }
  player.resume()
  await player.operation?.value
  #expect(player.state == .playing)
  #expect(player.positionMs == (explicit ? 14_200 : 62_000))
  await player.shutDown()
}

@Test(arguments: ["newer", "otherVersion", "oldRevision", "whileSeeking", "unsent", "explicit", "timer"])
@MainActor func pausedDisplayRefreshValidatesBothSidesOfTheRequest(scenario: String) async throws {
  let started = AsyncStream<Void>.makeStream()
  let release = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(progressRead: { edition in
    started.continuation.yield()
    if scenario == "whileSeeking" { for await _ in release.stream { break } }
    let resource = scenario == "otherVersion" ? Edition() : edition
    let point: Position = try Wire.decode(from: Data(resource.point(66_125).utf8))
    return ReadingProgress(itemId: edition.item, revision: scenario == "oldRevision" ? 6 : 18, position: point)
  })
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(1_500)
  if scenario == "unsent" { player.progress.connected = false }
  player.pause()
  if scenario == "explicit" { player.seek(22_200) }
  if scenario == "timer" { player.setSleep(chapters: 1) }
  player.releasePausedSession()
  await player.operation?.value
  await player.progress.flush(rig.edition.branch)
  player.progress.connected = true
  let task = Task {
    defer { started.continuation.finish() }
    await player.refreshPausedPosition()
  }
  if scenario == "whileSeeking" {
    for await _ in started.stream { break }
    player.seek(1_500)
    release.continuation.yield()
  }
  await task.value
  let read = await rig.requests.count("/api/v1/items/\(rig.edition.item)/progress")
  #expect(read == (["unsent", "explicit", "timer"].contains(scenario) ? 0 : 1))
  #expect(player.state == .paused && !player.hasSession && !player.wantsPlayback)
  let expected: Int64 = scenario == "newer" ? 66_125 : (scenario == "explicit" ? 22_200 : 1_500)
  #expect(player.positionMs == expected && player.clockMs == expected)
  if scenario == "newer" { #expect(player.chapter?.title == "三") }
  if scenario == "explicit" {
    player.resume()
    await player.operation?.value
    #expect(player.positionMs == 22_200 && player.state == .playing)
  }
  await player.shutDown()
}

@Test @MainActor func editingFutureEpisodesInvalidatesPreloadAndClampsSleep() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let first = rig.episodes[0]
  let next = rig.episodes[1]
  let alternative = PlayRequest(ReaderID(), title: "新节目", selection: first.selection)
  player.play(first, then: [next, alternative])
  await player.operation?.value
  rig.output.tick(51_000)
  player.setSleep(chapters: 3)
  #expect(rig.output.upcoming != nil)
  let session = player.activeLease
  let output = rig.output.current
  let sequence = player.sequenceID
  player.editUpcoming(first.id, playNext: false)
  #expect(player.sequenceID == sequence)
  player.editUpcoming(alternative.id, playNext: true)
  #expect(rig.output.upcoming == nil && player.staged == nil)
  #expect(player.sequenceID != sequence && player.queue == [alternative, next])
  #expect(player.current == first && player.positionMs == 51_000 && rig.output.current == output)
  #expect(player.activeLease == session && player.sleep == .episodes(3))
  player.editUpcoming(alternative.id, playNext: false)
  #expect(player.queue == [next] && player.sleep == .episodes(2))
  #expect(player.savedQueue?.following == [next])
  let filtered = try await PlayRequest.matching("２", in: [first, alternative, next])
  #expect(filtered == [next])
  let byTitle = try await PlayRequest.matching("节目", in: [first, alternative, next])
  #expect(byTitle == [alternative])
  player.editUpcoming(next.id, playNext: false)
  #expect(player.sleep == .episodes(1) && !player.hasSequence && !player.canNext)
  #expect(player.savedQueue?.current.position == rig.layout.position(at: 51_000))
  await player.shutDown()
}

@Test @MainActor func homeKeepsReleasedBookButRejectsUnrelatedSavedSelections() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  func recent(_ position: Position, current: Bool = true) -> ContinuingBook {
    ContinuingBook(
      itemId: rig.edition.item,
      title: "海岸",
      position: position,
      revision: 9,
      preview: PreviewInfo(coverUrl: nil, durationMs: rig.layout.durationMs, playable: true, versionMatches: current)
    )
  }
  let point = rig.layout.position(at: 17_500)
  let saved = SavedPlaybackQueue(rig.episodes[0], following: [rig.episodes[1]], cursor: point)
  player.savedQueue = saved
  #expect(HomeResume(library: nil, player: player, recent: recent(point))?.resumeList == saved)
  #expect(HomeResume(library: nil, player: player, recent: recent(point, current: false))?.resumeList == nil)
  #expect(HomeResume(library: nil, player: player, recent: recent(rig.layout.position(at: 18_000)))?.resumeList == nil)
  #expect(HomeResume(library: nil, player: player, recent: recent(rig.layout.position(at: 119_000)))?.resumeList == nil)
  let afterSleep = SavedPlaybackQueue(rig.episodes[1], following: [], cursor: nil, preceding: [rig.episodes[0]])
  #expect(afterSleep.matches(recent(rig.layout.position(at: 59_999))))
  #expect(!afterSleep.matches(recent(rig.layout.position(at: 59_998))))
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(5_500)
  player.pause()
  player.releasePausedSession()
  await player.operation?.value
  let lead = try #require(HomeResume(library: nil, player: player, recent: nil))
  #expect(lead.live && lead.isCurrent(player) && !player.hasSession)
  #expect(player.clockMs == 5_500)
  await player.shutDown()
}

@Test @MainActor func loadedQueueUsesOnlyTheMatchingDeviceInventoryAndPreservesDamagedRecords() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let entries = rig.episodes
  let upcoming = (3...1000).map { PlayRequest(ReaderID(), title: "第 \($0) 集") }
  player.play(entries[0], then: [entries[1]] + upcoming)
  await player.operation?.value
  player.next()
  await player.operation?.value
  player.seek(88_888)
  player.pause()
  let snapshot = try DownloadInventory(files: rig.files, identity: player.api.identity)
  let file = rig.files.folder.appendingPathComponent(SavedPlaybackQueue.file)
  let corrupt = Data("incomplete write".utf8)
  try corrupt.write(to: file)
  func cold() -> ReaderPlayer {
    ReaderPlayer(api: player.api, sessions: player.sessions, progress: player.progress, output: OutputStub())
  }
  let restored = cold()
  restored.restoreQueue(from: rig.files, inventory: snapshot)
  #expect(restored.savedQueue?.following == upcoming && restored.savedQueue?.preceding == [entries[0]])
  #expect(restored.savedQueue?.current.position?.bookMs == 88_888 && restored.notice == nil)
  let invalid = try DownloadInventory(files: rig.files, identity: player.api.identity)
  let other = cold()
  other.restoreQueue(from: rig.files, inventory: invalid)
  #expect(other.savedQueue == nil && other.notice != nil && !invalid.damaged)
  #expect(try Data(contentsOf: file) == corrupt)
  let identity = ReaderIdentity(origin: Fixture.origin, userId: ReaderID(), deviceId: Fixture.device)
  let otherFiles = try DeviceFiles(
    identity: identity,
    root: rig.files.folder.deletingLastPathComponent().deletingLastPathComponent()
  )
  let unrelated = cold()
  unrelated.restoreQueue(from: otherFiles, inventory: snapshot)
  #expect(unrelated.notice != nil && unrelated.savedQueue == nil && unrelated.queueFiles == nil)
  await player.shutDown()
}

@Test @MainActor func temporaryQueueCanInsertMoveUndoAndSaveWithoutRestartingPlayback() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let head = rig.episodes[0]
  let second = rig.episodes[1]
  let history = PlayRequest(ReaderID(), title: "已听")
  let extras = (1...4).map { PlayRequest(ReaderID(), title: "专辑 \($0)") }
  player.play(head, then: [second], precededBy: [history])
  await player.operation?.value
  rig.output.tick(41_213)
  player.pause()
  let id = rig.output.current
  let old = try #require(player.queueAnchor)
  let added = try player.enqueue([head, history, second] + extras + [extras[0]], placement: .end, at: old)
  #expect(added == 4 && player.queue == [second] + extras)
  #expect(player.moveUpcoming([0], to: 5, at: old) == nil)
  #expect(throws: ReaderError.self) { try player.enqueue([head], placement: .next, at: old) }
  let anchor = try #require(player.queueAnchor)
  let next = try player.enqueue([extras[2], second, extras[2]], placement: .next, at: anchor)
  #expect(next == 2 && player.queue == [extras[2], second, extras[0], extras[1], extras[3]])
  let start = try #require(player.queueAnchor)
  #expect(player.moveUpcoming([5], to: 3, at: start) == nil)
  #expect(player.moveUpcoming([2], to: 6, at: start) == nil)
  let edit = try #require(player.moveUpcoming([1, 3], to: 5, at: start))
  #expect(player.queue == [extras[2], extras[0], extras[3], second, extras[1]])
  let complete = try player.collectionMembers(fromCurrent: false, tracks: true)
  #expect(complete == [history.id, head.id] + player.queue.map(\.id))
  #expect(try player.collectionMembers(fromCurrent: true, tracks: true) == [head.id] + player.queue.map(\.id))
  #expect(throws: ReaderError.self) { try player.collectionMembers(fromCurrent: false, tracks: false) }
  player.undoQueueEdit(edit)
  #expect(player.queue == [extras[2], second, extras[0], extras[1], extras[3]])
  #expect(player.savedQueue?.following == player.queue)
  let updated = try #require(player.queueAnchor)
  let cleared = try #require(player.clearUpcoming(at: updated))
  #expect(player.queue.isEmpty && player.preceding == [history])
  #expect(player.current == head && player.positionMs == 41_213 && player.state == .paused)
  #expect(rig.output.current == id && rig.output.loads == 1)
  player.undoQueueEdit(cleared)
  #expect(player.queue.count == 5)
  let restore = try SavedPlaybackQueue.read(from: rig.files)
  #expect(restore?.following == player.queue && restore?.current.position?.bookMs == 41_213)
  let late = try #require(player.queueAnchor)
  player.play(second)
  await player.operation?.value
  #expect(player.clearUpcoming(at: late) == nil)
  player.undoQueueEdit(cleared)
  #expect(player.current == second && player.queue.isEmpty)
  await player.shutDown()
}

@Test @MainActor func bookmarkInsideSelectedTrackPreservesQueueAndRejectsOtherTracks() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let entries = rig.episodes
  player.play(entries[0], then: [entries[1]])
  await player.operation?.value
  rig.output.tick(4_100)
  player.pause()
  let session = player.activeLease
  let source = player.queueAnchor
  #expect(player.jumpWithinCurrent(rig.whole.resuming(rig.layout.position(at: 40_920))))
  #expect(player.state == .playing && player.positionMs == 40_920)
  #expect(player.activeLease == session && player.queueAnchor == source && player.queue == [entries[1]])
  #expect(rig.output.loads == 1)
  #expect(!player.jumpWithinCurrent(rig.whole.resuming(rig.layout.position(at: 60_000))))
  #expect(!player.jumpWithinCurrent(entries[1].resuming(rig.layout.position(at: 5_000))))
  #expect(!player.jumpWithinCurrent(rig.whole.onDevice(rig.edition.version).resuming(rig.layout.position(at: 5_000))))
  #expect(player.positionMs == 40_920 && player.queue == [entries[1]])
  await player.shutDown()
}

@Test @MainActor func crossEpisodeBookmarkKeepsTheEditedSequenceAndHonorsExactTime() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let episodes = rig.episodes
  let other = PlayRequest(ReaderID(), title: "另一张专辑")
  player.play(episodes[0], then: [other, episodes[1]])
  await player.operation?.value
  player.skip = SkipSettings(itemId: rig.edition.item, revision: 1, introSeconds: 15, outroSeconds: 0)
  player.setSleep(minutes: 25)
  let timer = player.sleep
  let sequence = player.sequenceID
  let session = player.activeLease?.sessionId
  let second = rig.layout.position(at: 61_733)
  rig.output.tick(4_514)
  player.pause()
  #expect(!player.jumpToQueuedEpisode(rig.whole.onDevice(rig.edition.version).resuming(second)))
  #expect(!player.jumpToQueuedEpisode(episodes[0].resuming(second)))
  #expect(!player.jumpToQueuedEpisode(rig.whole.resuming(rig.layout.position(at: rig.layout.durationMs))))
  #expect(player.jumpToQueuedEpisode(rig.whole.resuming(second)))
  await player.operation?.value
  #expect(player.state == .playing && player.positionMs == 61_733 && rig.output.mediaMs == 1_733)
  #expect(player.preceding == [episodes[0], other] && player.queue.isEmpty)
  #expect(player.sequenceID == sequence && player.sleep == timer && player.activeLease?.sessionId == session)
  let first = rig.layout.position(at: 1_150)
  #expect(player.jumpToQueuedEpisode(rig.whole.resuming(first)))
  await player.operation?.value
  #expect(player.positionMs == 1_150 && rig.output.mediaMs == 1_150)
  #expect(player.preceding.isEmpty && player.queue == [other, episodes[1]])
  let directory = PlayRequest(
    rig.edition.item,
    title: rig.whole.title,
    position: rig.layout.position(at: 60_000),
    fromDirectory: true
  )
  #expect(player.jumpToQueuedEpisode(directory))
  await player.operation?.value
  #expect(player.positionMs == 75_000 && rig.output.mediaMs == 15_000)
  #expect(player.sleep == timer && player.sequenceID == sequence && player.activeLease?.sessionId == session)
  let snapshot = try #require(try SavedPlaybackQueue.read(from: rig.files))
  #expect(snapshot.current.position?.bookMs == 75_000 && snapshot.preceding == [episodes[0], other])
  await player.shutDown()
}

@Test @MainActor func swipingBetweenResumeCardsDoesNotChangeAudioOrDuplicateTheLiveBook() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  rig.output.tick(18_400)
  let second = ReaderID()
  let third = ReaderID()
  func recent(_ id: ReaderID) -> ContinuingBook {
    ContinuingBook(
      itemId: id,
      title: id.description,
      position: rig.layout.position(at: 44_500),
      revision: 1,
      preview: nil
    )
  }
  let current = rig.output.current
  let revision = player.sequenceID
  let next = [second, second, rig.edition.item, third, rig.edition.item].map(recent)
  let cards = HomeResume.cards(library: nil, player: player, recent: next)
  #expect(cards.map(\.id) == [rig.edition.item, second, third])
  #expect(cards.first?.live == true && cards.last?.savedMs == 44_500)
  #expect(HomeResume.cards(library: ReaderID(), player: player, recent: [recent(second)]).map(\.id) == [second])
  #expect(
    HomeResume.cards(library: nil, player: player, recent: (0..<1_000).map { _ in recent(ReaderID()) }).count == 24
  )
  #expect(
    rig.output.current == current && player.sequenceID == revision && player.positionMs == 18_400
      && player.state == .playing
  )
  await player.shutDown()
}
