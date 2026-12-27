import Foundation
import Testing

@testable import AudnextCore

/// Two tracks with three embedded chapters. The first boundary is inside
/// the first file. Simulated media time and system controls are independent.
@MainActor
private struct PlaybackRig {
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

  init() throws {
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
    let stub = Stub { request, _ in
      let path = request.url?.path ?? ""
      if path.hasSuffix("/\(book.item)") { return Response(200, data: withChapters(book.detail)) }
      if path.hasSuffix("/skip-settings") { return Response(404) }
      if path.hasSuffix("/sessions") {
        struct Creation: Decodable { let startPosition: Position? }
        let start: Creation = try Wire.decode(from: #require(request.httpBody))
        let ms = start.startPosition?.bookMs ?? 0
        return Response(201, data: withChapters(book.playback(at: ms, start: ms)))
      }
      if path.hasSuffix("/playback") {
        struct Target: Decodable { let position: Position }
        let target: Target = try Wire.decode(from: #require(request.httpBody))
        return Response(200, data: withChapters(book.playback(at: target.position.bookMs)))
      }
      if path.hasSuffix("/close") { return Response(200, data: Data(book.lease("closed").utf8)) }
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
