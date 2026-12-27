import Foundation
import Testing

@testable import AudnextCore

@Test func wholeBookClock() throws {
  let edition = Edition()
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  #expect(layout.position(at: 59_999).trackId == edition.first)
  #expect(layout.position(at: 60_000).trackId == edition.second)
  #expect(layout.position(at: 60_000).trackMs == 0)
  #expect(layout.position(at: 150_000).trackMs == 90_000)
  for mode in ["direct", "remux", "transcode"] {
    let response: Playback = try Wire.decode(from: edition.playback(at: 75_500, mode: mode))
    let media = try #require(try response.slice(at: 75_500))
    #expect(media.assetTime(75_500) == (mode == "transcode" ? 5500 : 15_500))
    #expect(media.bookTime(media.assetTime(75_500)) == 75_500)
    #expect(!media.includes(media.endMs))
  }
  let data = String(decoding: edition.playback(), as: UTF8.self)
    .replacingOccurrences(of: "/api/v1/media", with: "https://outside.example/api/v1/media")
  let invalid: Playback = try Wire.decode(from: Data(data.utf8))
  #expect(throws: ReaderError.invalidResponse) { try invalid.slice(at: 0) }

  let now = ContinuousClock.now
  var meter = ListeningMeter(at: 1000, speed: 2, now: now)
  _ = meter.sample(at: 21_000, now: now.advanced(by: .seconds(10)))
  let marks = meter.sample(at: 80_000, now: now.advanced(by: .seconds(11)))
  #expect(marks.map(\.action) == [.listen, .seek])
  #expect(marks.compactMap(\.listenedMs) == [10_000])
  #expect(marks.compactMap(\.heardRange) == [1000..<21_000])
}

@Test @MainActor func automaticTrackChangeAndRelease() async throws {
  let edition = Edition()
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path == "/api/v1/items/\(edition.item)" { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback(at: 59_500, start: 59_500)) }
    if path.hasSuffix("/playback") { return Response(200, data: edition.playback(at: 61_000, start: 59_500)) }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed", start: 59_500).utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  progress.limit = 10
  let audio = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: audio)
  _ = try await api.book(edition.item)
  #expect(await stub.count("/api/v1/playback/sessions") == 0)
  player.play(PlayRequest(edition.item, title: "海岸"))
  await player.operation?.value
  #expect(player.state == .playing)
  #expect(audio.mediaMs == 59_500)
  let old = try #require(audio.current)
  audio.tick(59_800)
  #expect(audio.upcoming != nil)
  audio.event?(old, .ended)
  #expect(audio.advances == 1)
  await player.operation?.value
  #expect(audio.mediaMs == 0)
  #expect(player.track?.id == edition.second)
  audio.event?(old, .failed(.transport))
  #expect(player.state == .playing)
  audio.tick(1_000)
  audio.control?(.mediaServicesReset)
  #expect(audio.current == nil)
  #expect(!player.wantsPlayback)
  #expect(player.state == .paused)
  #expect(player.positionMs == 61_000)
  audio.control?(.play)
  await player.operation?.value
  #expect(audio.mediaMs == 1_000)
  #expect(player.state == .playing)
  player.pause()
  #expect(player.positionMs == 61_000)
  let path = "/api/v1/playback/sessions/\(edition.session)/close"
  #expect(await stub.count(path) == 0)
  await player.shutDown()
  #expect(await stub.count(path) == 1)
  #expect(progress.branches.isEmpty)
  #expect(progress.problems.isEmpty)
  #expect(try files.names(ending: ProgressBranch.suffix).isEmpty)
}

@Test(arguments: [false, true])
func creationTimeoutUsesSameKeyAndBody(retryRateLimited: Bool) async throws {
  let edition = Edition()
  let stub = Stub { request, count in
    if request.url?.path.hasSuffix("/cancel-creation") == true { return Response(204) }
    if count == 2, retryRateLimited { return Response(429) }
    throw ReaderError.network
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let command = CreatePlayback(
    device: Fixture.device,
    item: edition.item,
    timeline: layout,
    startMs: nil,
    mode: .automatic
  )
  let expected = retryRateLimited ? ReaderError.server(429, "") : ReaderError.network
  await #expect(throws: expected) { try await sessions.create(command) }
  let requests = await stub.all()
  #expect(requests.count == 3)
  #expect(requests.last?.url?.path.hasSuffix("/cancel-creation") == true)
  #expect(Set(requests.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }).count == 1)
  #expect(Set(requests.compactMap(\.httpBody)).count == 1)
}

@Test @MainActor func selectedEpisodesKeepOneSessionAndRestoreTheirCursor() async throws {
  let edition = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path == "/api/v1/items/\(edition.item)" { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/playback") {
      struct Target: Decodable { let position: Position }
      let request: Target = try Wire.decode(from: #require(request.httpBody))
      return Response(200, data: edition.playback(at: request.position.bookMs))
    }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let audio = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: audio)
  player.restoreQueue(from: files)
  let entries = timeline.tracks.map {
    PlayRequest(edition.item, title: "海岸", selection: TrackSelection(version: timeline.mediaVersionId, track: $0))
  }
  let last = PlayRequest(ReaderID(), title: "晚风")
  player.play(entries[0], then: [entries[1], last])
  await player.operation?.value
  let live = try #require(HomeResume(library: nil, player: player, recent: nil))
  #expect(live.live && live.id == edition.item && live.isCurrent(player))
  #expect(HomeResume(library: ReaderID(), player: player, recent: nil) == nil)
  #expect(audio.info?.durationMs == 60_000)
  #expect(audio.info?.selection == entries[0].id && audio.info?.queueCount == 3 && audio.info?.queueIndex == 0)
  audio.tick(59_500)
  #expect(audio.upcoming != nil)
  audio.tick(60_000)
  await player.operation?.value
  #expect(player.current?.id == entries[1].id)
  #expect(audio.advances == 1)
  #expect(audio.info?.durationMs == 90_000)
  #expect(audio.info?.selection == entries[1].id && audio.info?.queueIndex == 1 && audio.info?.queueCount == 3)
  player.privateLockScreen = true
  #expect(audio.info?.chapter == nil && audio.info?.title == "Audnext" && audio.info?.queueCount == 1)
  player.privateLockScreen = false
  #expect(audio.info?.positionMs == 0)
  audio.control?(.seek(5200))
  await player.operation?.value
  #expect(player.positionMs == 65_200)
  player.pause()
  let restored = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: OutputStub())
  restored.restoreQueue(from: files)
  #expect(!restored.hasSession)
  #expect(restored.savedQueue?.current.position == timeline.position(at: 65_200))
  #expect(restored.savedQueue?.following == [last])
  #expect(restored.savedQueue?.preceding == [entries[0]])
  audio.control?(.previous)
  await player.operation?.value
  #expect(player.current?.id == entries[0].id && player.positionMs == 0 && !player.wantsPlayback)
  #expect(player.preceding.isEmpty && player.queue == [entries[1], last])
  #expect(audio.info?.queueIndex == 0 && audio.info?.queueCount == 3)
  player.selectEntry(entries[1].id, startPlayback: true)
  await player.operation?.value
  #expect(player.state == .playing && player.positionMs == 60_000)
  #expect(player.preceding == [entries[0]] && player.queue == [last])
  #expect(audio.info?.queueIndex == 1 && audio.info?.queueCount == 3)
  audio.tick(5_200)
  let oldSequence = audio.info?.sequenceID
  player.play(entries[1], then: [])
  #expect(player.queue.isEmpty && player.savedQueue?.following.isEmpty == true)
  #expect(audio.info?.queueIndex == 0 && audio.info?.queueCount == 1)
  #expect(audio.info?.sequenceID != oldSequence && player.positionMs == 65_200)
  #expect(await stub.count("/api/v1/playback/sessions") == 1)
  player.stop()
  await player.shutDown()
  #expect(try files.names(ending: SavedPlaybackQueue.file).isEmpty)
}

@Test @MainActor func singleEpisodeReplacesBothSavedAndPreloadedLists() async throws {
  let edition = Edition()
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let episodes = layout.tracks.map {
    PlayRequest(edition.item, title: "海岸", selection: TrackSelection(version: layout.mediaVersionId, track: $0))
  }
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let audio = OutputStub()
  let player = try ReaderPlayer(
    api: api,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files),
    output: audio
  )
  try files.save(SavedPlaybackQueue(episodes[0], following: [episodes[1]], cursor: nil), as: SavedPlaybackQueue.file)
  player.restoreQueue(from: files)
  player.play(episodes[0], then: [])
  await player.operation?.value
  #expect(player.queue.isEmpty && player.savedQueue?.following.isEmpty == true)
  player.play(episodes[0], then: [episodes[0], episodes[1], episodes[1]])
  #expect(player.queue == [episodes[1]])
  audio.tick(59_500)
  #expect(audio.upcoming != nil)
  player.play(episodes[0])
  #expect(audio.upcoming == nil && player.queue.isEmpty && audio.info?.hasNext == false)
  audio.tick(60_000)
  await player.operation?.value
  #expect(audio.advances == 0 && player.state == .idle)
  let book = PlayRequest(edition.item, title: "海岸")
  player.play(book, then: [episodes[1]])
  await player.operation?.value
  player.pause()
  player.setSleep(chapters: 1)
  let before = audio.info?.sequenceID
  player.play(book)
  #expect(player.state == .playing && player.queue == [episodes[1]])
  #expect(player.sleep != nil && audio.info?.sequenceID == before)
  player.play(book, then: [])
  #expect(player.queue.isEmpty && audio.info?.sequenceID != before)
  await player.shutDown()
}

@Test func exactTimeInputRespectsTheCurrentSelection() {
  let range: ClosedRange<Int64> = 60_000...150_000
  for text in ["15.5", "0：15.50", "0:00:15.500", " ００：１５．５ ", "１５。５０", "١٥٫٥"] {
    #expect(ListeningTime.destination(text, within: range) == 75_500)
  }
  #expect(ListeningTime.destination("1:29.999", within: range) == 149_999)
  for wrong in ["-1", "90", ":12", "1:60", "0.0001", "9223372036854775807:59", "100:50:32"] {
    #expect(ListeningTime.destination(wrong, within: range) == nil)
  }
  #expect(ListeningTime.timerCount(" ３６０ ", maximum: 360) == 360)
  #expect(ListeningTime.timerCount("۰۹", maximum: 9) == 9)
  for invalid in ["０", "３６１", "²", "三", "1.5", "1:00", "+12", "１２ 分钟", String(repeating: "1", count: 100)] {
    #expect(ListeningTime.timerCount(invalid, maximum: 360) == nil)
  }
}

@Test @MainActor func removingDownloadUpdatesColdAndActivePlaybackLists() throws {
  let api = try Fixture.client(Stub { _, _ in Response(404) })
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let player = try ReaderPlayer(
    api: api,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files),
    output: OutputStub()
  )
  let edition = Edition()
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let entries = layout.tracks.map {
    PlayRequest(
      edition.item,
      title: "海岸",
      selection: TrackSelection(version: edition.version, track: $0),
      download: edition.version
    )
  }
  let current = PlayRequest(ReaderID(), title: "晚风")
  let tail = PlayRequest(ReaderID(), title: "回声")
  let saved = SavedPlaybackQueue(current, following: [entries[1], tail], cursor: nil, preceding: [entries[0]])
  try files.save(saved, as: SavedPlaybackQueue.file)
  player.restoreQueue(from: files)
  #expect(player.savedQueue == saved)
  player.removeDownloadedEntries(edition.version)
  let updated: SavedPlaybackQueue = try #require(try files.load(SavedPlaybackQueue.file))
  #expect(updated.current == current && updated.preceding == nil && updated.following == [tail])
  player.current = current
  player.preceding = [entries[0]]
  player.queue = [entries[1], tail]
  player.removeDownloadedEntries(edition.version)
  #expect(player.preceding.isEmpty && player.queue == [tail] && player.savedQueue == updated)
}

@Test @MainActor func sleepingAtEpisodeEndPresentsOneTrackAndResumesTheNext() async throws {
  let edition = Edition()
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let entries = layout.tracks.map {
    PlayRequest(edition.item, title: "海岸", selection: TrackSelection(version: layout.mediaVersionId, track: $0))
  }
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let audio = OutputStub()
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: audio)
  player.restoreQueue(from: files)
  player.play(entries[0], then: [entries[1]])
  await player.operation?.value
  player.setSleep(chapters: 1)
  audio.tick(60_000)
  #expect(player.positionMs == 60_000 && player.state == .paused && !player.wantsPlayback)
  #expect(player.current?.id == entries[0].id && player.track?.id == edition.first && audio.info?.chapter == "上集")
  #expect(audio.loads == 1 && audio.current == nil)
  let cold = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: OutputStub())
  cold.restoreQueue(from: files)
  #expect(cold.savedQueue?.current.id == entries[1].id && cold.savedQueue?.preceding == [entries[0]])
  #expect(!cold.hasSession && cold.savedQueue?.following.isEmpty == true)
  audio.control?(.play)
  await player.operation?.value
  #expect(audio.loads == 2 && player.state == .playing && audio.mediaMs == 0)
  #expect(player.current?.id == entries[1].id && player.track?.id == edition.second && audio.info?.chapter == "下集")
  #expect(await stub.count("/api/v1/playback/sessions") == 1)
  await player.shutDown()
}
