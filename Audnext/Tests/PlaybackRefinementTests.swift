import Foundation
import Testing

@testable import AudnextCore

@Test @MainActor func skipEditReopensAndServerWinsConflict() async throws {
  let book = ReaderID()
  let stub = Stub { request, attempt in
    if request.httpMethod == "PUT" {
      if attempt == 1 { return Response(429) }
      return Response(409, data: Data(#"{"code":"REVISION_MISMATCH"}"#.utf8))
    }
    return Response(
      200,
      data: Data(
        """
        {"item_id":"\(book)","revision":3,"intro_seconds":17,"outro_seconds":8}
        """.utf8
      )
    )
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let edits = try SkipStore(api: api, files: files)
  let original = SkipSettings(itemId: book, revision: 2, introSeconds: 30, outroSeconds: 12)
  let result = try await edits.save(original, intro: 0, outro: 0, online: false)
  #expect(result == .pending && edits.pending == 1)
  #expect(await stub.all().isEmpty)
  #expect(await edits.upload(book) == .pending)
  edits.close()
  let restored = try SkipStore(api: api, files: files)
  #expect(restored.pending == 1)
  #expect(restored.local(book, fallback: original).introSeconds == 0)
  #expect(await restored.upload(book) == .conflict)
  let sent = await stub.all()
  #expect(sent.count == 3)
  let key = try #require(sent[0].value(forHTTPHeaderField: "Idempotency-Key"))
  #expect(sent[1].value(forHTTPHeaderField: "Idempotency-Key") == key)
  #expect(sent[0].httpBody == sent[1].httpBody)
  #expect(restored.pending == 0 && restored.local(book).revision == 3)
  #expect(restored.local(book).introSeconds == 17)
  let stale = try await restored.save(original, intro: 30, outro: 0, online: true)
  #expect(stale == .conflict)
  #expect(await stub.all().count == 3)
}

@Test @MainActor func oldServerCanUseLocalSkip() async throws {
  let book = ReaderID()
  let api = try Fixture.client(Stub { _, _ in Response(404) })
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let edits = try SkipStore(api: api, files: files)
  let result = try await edits.save(edits.local(book), intro: 15, outro: 12, online: true)
  #expect(result == .local && edits.pending == 0)
  let reopened = try SkipStore(api: api, files: files)
  let local = await reopened.read(book, online: true)
  #expect(local.introSeconds == 15 && local.outroSeconds == 12)
}

@Test @MainActor func exactSeeksAndFinishChapterSleep() async throws {
  let edition = Edition()
  let api = try Fixture.client(Stub { _, _ in throw ReaderError.network })
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let player = try ReaderPlayer(
    api: api,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files),
    output: OutputStub()
  )
  let book: BookDetail = try Wire.decode(from: edition.detail)
  let layout = try book.checkedTimeline()
  let start = layout.position(at: 60000)
  let directory = PlayRequest(edition.item, title: book.title, position: start, fromDirectory: true)
  #expect(directory.onDevice(edition.version).startsChapter)
  #expect(!directory.resuming(start).startsChapter)
  let exact = PlayRequest(edition.item, title: book.title, position: start)
  #expect(!exact.startsChapter)
  #expect(try exact.start(in: layout) == 60000)
  player.current = directory
  player.timeline = layout
  player.book = book
  player.skip = SkipSettings(itemId: book.id, revision: 1, introSeconds: 45, outroSeconds: 20)
  #expect(player.chapterStart(0) == 0)
  #expect(player.chapterStart(60000) == 105000)
  #expect(player.chapterStart(61000) == 61000)
  player.positionMs = 15000
  player.wantsPlayback = true
  player.setSleep(minutes: 5)
  let firstPlan = player.sleep
  player.finishChapter = true
  #expect(player.sleep == firstPlan)
  player.timerExpired()
  #expect(player.sleep == .chapter(60000) && player.wantsPlayback)
  player.observeTime(60000)
  #expect(player.positionMs == 60000 && player.state == .paused && player.sleep == nil)
  #expect(player.resumeAtChapter && !player.wantsPlayback)
  player.seek(61000)
  #expect(player.pausedSeek?.bookMs == 61000 && !player.resumeAtChapter)
  player.wantsPlayback = true
  player.finishChapter = false
  player.setSleep(minutes: 1)
  player.timerExpired()
  #expect(player.state == .paused && !player.resumeAtChapter)
  #expect(ListeningTime.percent(1, of: 1_000_000) == "<0.01%")
  #expect(ListeningTime.percent(1, of: 3) == "33.33%")
  #expect(BookDetail.cleanIntroduction("  初见\u{0060}n第二段\\n结尾 ") == "初见\n第二段\n结尾")
}

@MainActor private func eventually(_ condition: @MainActor () -> Bool) async throws {
  for _ in 0..<400 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(5))
  }
  Issue.record("收藏状态未在时限内更新")
}

@Test @MainActor func feedbackCommandIsBoundIdempotentAndRollsBack() async throws {
  let edition = Edition()
  let stub = Stub { request, _ in
    if request.httpMethod == "GET" {
      try await Task.sleep(for: .milliseconds(45))
      return Response(
        200,
        data: Data(
          """
          {"media_version_id":"\(edition.version)","track_ids":[]}
          """.utf8
        )
      )
    }
    if request.httpMethod == "PUT" && request.url?.path.hasSuffix(edition.first.description) == true {
      return Response(204)
    }
    return Response(403)
  }
  let hearts = try PlaybackFavorites(api: Fixture.client(stub))
  hearts.select(item: edition.item, version: edition.version, track: edition.first)
  let first = try #require(hearts.target)
  hearts.set(true, for: first)
  hearts.set(true, for: first)
  try await eventually { hearts.active == true && !hearts.writing }
  hearts.set(true, for: first)
  #expect(await stub.all().count == 2)
  hearts.set(false, for: first)
  #expect(hearts.active == false)
  try await eventually { !hearts.writing }
  #expect(hearts.active == true)
  hearts.select(item: edition.item, version: edition.version, track: edition.second)
  #expect(hearts.active == false)
  hearts.set(true, for: first)
  #expect(await stub.all().count == 3)
  hearts.select(item: edition.item, version: edition.version, track: edition.first)
  #expect(hearts.active == true && hearts.target != first)
  hearts.set(false, for: first)
  #expect(hearts.active == true && !hearts.writing)
  hearts.reset()
}

@Test @MainActor func slowFavoriteReadCannotReplayAfterTimeoutOrSwitch() async throws {
  let edition = Edition()
  let stub = Stub { _, _ in
    try? await Task.sleep(for: .milliseconds(130))
    return Response(
      200,
      data: Data(
        """
        {"media_version_id":"\(edition.version)","track_ids":[]}
        """.utf8
      )
    )
  }
  let controller = try PlaybackFavorites(api: Fixture.client(stub))
  controller.wait = .milliseconds(15)
  controller.select(item: edition.item, version: edition.version, track: edition.first)
  controller.set(true, for: try #require(controller.target))
  controller.select(item: edition.item, version: edition.version, track: edition.second)
  controller.set(true, for: try #require(controller.target))
  try await eventually { controller.requested == nil }
  #expect(controller.active == nil && !controller.writing)
  #expect(await stub.all().allSatisfy { $0.httpMethod == "GET" })
  controller.reset()
}

@Test(arguments: [false, true])
@MainActor func boundedTranscodePreloadsOnlyAfterLastByte(sleepAfterPrefetch: Bool) async throws {
  let edition = Edition()
  let future = ReaderID()
  let stub = Stub { request, attempt in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") {
      let initial = String(decoding: edition.playback(at: 55000, mode: "transcode", start: 55000), as: UTF8.self)
        .replacingOccurrences(of: "\"time_origin_ms\":70000", with: "\"time_origin_ms\":0")
        .replacingOccurrences(of: "\"window_end_ms\":130000", with: "\"window_end_ms\":60000")
      return Response(201, data: Data(initial.utf8))
    }
    if path.hasSuffix("/playback") {
      struct Target: Decodable {
        let ifTargetId: ReaderID?
        let position: Position
        let forceTranscode: Bool?
      }
      let target: Target = try Wire.decode(from: #require(request.httpBody))
      if attempt == 1 {
        #expect(target.ifTargetId == edition.target)
      } else {
        #expect(sleepAfterPrefetch && attempt == 2 && target.ifTargetId == nil)
      }
      #expect(target.position.bookMs == 60000 && target.position.trackId == edition.second)
      #expect(target.forceTranscode == nil)
      let next = String(decoding: edition.playback(at: 60000, start: 55000), as: UTF8.self)
        .replacingOccurrences(of: edition.target.description, with: future.description)
      return Response(200, data: Data(next.utf8))
    }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed", start: 55000).utf8)) }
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
  player.play(PlayRequest(edition.item, title: "海岸"))
  await player.operation?.value
  #expect(player.state == .playing && player.mode == .transcode)
  let old = try #require(audio.current)
  audio.bufferedThrough = 59_000
  audio.tick(56_000)
  #expect(player.prefetch == nil && audio.upcoming == nil)
  audio.bufferedThrough = 60_000
  player.setSleep(chapters: 1)
  audio.tick(57_000)
  #expect(player.prefetch == nil && audio.upcoming == nil)
  player.cancelSleep()
  audio.tick(58_000)
  await player.prefetch?.value
  #expect(audio.upcoming != nil && player.playback?.targetId == edition.target && player.positionMs == 58000)
  if sleepAfterPrefetch { player.setSleep(chapters: 1) }
  audio.tick(60_000)
  if sleepAfterPrefetch {
    #expect(player.state == .paused && player.playback == nil && player.positionMs == 60_000)
    #expect(audio.current == nil && audio.upcoming == nil)
    player.resume()
    await player.operation?.value
  }
  let advances = sleepAfterPrefetch ? 0 : 1
  #expect(audio.advances == advances && player.playback?.targetId == future && player.mode == .direct)
  #expect(player.positionMs == 60000 && audio.mediaMs == 0 && player.state == .playing)
  audio.event?(old, .ended)
  #expect(audio.advances == advances && player.track?.id == edition.second)
  await player.shutDown()
}

@Test @MainActor func stalePreselectionFallsBackWithoutPausing() async throws {
  let edition = Edition()
  let stub = Stub { request, attempt in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") {
      let initial = String(decoding: edition.playback(at: 56000, mode: "transcode", start: 56000), as: UTF8.self)
        .replacingOccurrences(of: "\"time_origin_ms\":70000", with: "\"time_origin_ms\":0")
        .replacingOccurrences(of: "\"window_end_ms\":130000", with: "\"window_end_ms\":60000")
      return Response(201, data: Data(initial.utf8))
    }
    if path.hasSuffix("/playback") {
      let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
      if attempt == 1 {
        #expect(body.contains("if_target_id"))
        return Response(409, data: Data(#"{"code":"PLAYBACK_TARGET_CHANGED"}"#.utf8))
      }
      #expect(!body.contains("if_target_id"))
      return Response(200, data: edition.playback(at: 60000, start: 56000))
    }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed", start: 56000).utf8)) }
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
  player.play(PlayRequest(edition.item, title: "海岸"))
  await player.operation?.value
  audio.bufferedThrough = 60000
  audio.tick(57000)
  await player.prefetch?.value
  #expect(audio.upcoming == nil && player.state == .playing && player.notice == nil)
  audio.tick(60000)
  await player.operation?.value
  #expect(player.state == .playing && audio.mediaMs == 0 && audio.loads == 2)
  await player.shutDown()
}

@Test @MainActor func sourceSwitchHoldsCursorAndSleepWithSingleSlot() async throws {
  let edition = Edition()
  let stub = Stub { request, count in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") {
      if count == 1 { return Response(201, data: edition.playback(at: 75000, start: 75000)) }
      let data = try #require(request.httpBody)
      struct Command: Decodable {
        struct Caps: Decodable { let hls: Bool; let formats: [[String: String]] }
        let startPosition: Position
        let capabilities: Caps
      }
      let command = try Wire.decode(Command.self, from: data)
      #expect(command.startPosition.bookMs == 76000)
      #expect(command.capabilities.formats.isEmpty && command.capabilities.hls)
      return Response(201, data: edition.playback(at: 76000, mode: "transcode", start: 76000))
    }
    if path.hasSuffix("/close") {
      return Response(200, data: Data(edition.lease("closed", start: count == 1 ? 75000 : 76000).utf8))
    }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let output = OutputStub()
  let player = try ReaderPlayer(
    api: api,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files),
    output: output
  )
  player.play(PlayRequest(edition.item, title: "海岸"))
  await player.operation?.value
  output.tick(16000)
  player.setSleep(minutes: 15)
  let plan = player.sleep
  player.pause()
  player.changeSource(to: .hls)
  await player.operation?.value
  let paths = await stub.all().compactMap { $0.url?.lastPathComponent }.filter { $0 == "sessions" || $0 == "close" }
  #expect(Array(paths.prefix(3)) == ["sessions", "close", "sessions"])
  #expect(player.positionMs == 76000 && !player.wantsPlayback && player.sleep == plan)
  #expect(player.sessionPreference == .hls && player.mode == .transcode && player.preference == .automatic)
  #expect(output.mediaMs == 6000)
  await player.shutDown()
}

@Test @MainActor func retryingFavoriteStatusStillHasATimeLimit() async throws {
  let edition = Edition()
  let expiry = AsyncStream<Void>.makeStream()
  let suspended = AsyncStream<Void>.makeStream()
  let stub = Stub { request, attempt in
    if attempt == 1 { return Response(503) }
    // Only the second GET starts the controlled timeout. The first
    // failure must not accidentally be the timeout under scheduler load.
    expiry.continuation.yield()
    for await _ in suspended.stream { break }
    return Response(
      200,
      data: Data(
        """
        {"media_version_id":"\(edition.version)","track_ids":[]}
        """.utf8
      )
    )
  }
  let hearts = try PlaybackFavorites(api: Fixture.client(stub))
  var errors: [String] = []
  hearts.changed = { message in if let message { errors.append(message) } }
  hearts.select(item: edition.item, version: edition.version, track: edition.first)
  let target = try #require(hearts.target)
  hearts.set(true, for: target)
  try await eventually { errors.count == 1 }
  hearts.sleepUntil = { _ in
    for await _ in expiry.stream { return }
    throw CancellationError()
  }
  hearts.set(true, for: target)
  try await eventually { hearts.requested == nil }
  #expect(errors.count == 2 && hearts.active == nil && !hearts.writing)
  #expect(errors.last == "还未取得收藏状态，请稍后重试。")
  let requests = await stub.all().map(\.httpMethod)
  #expect(requests == ["GET", "GET"])
  hearts.reset()
}

@Test @MainActor func delayedTimerCannotApplyAnExpiredFavoriteTap() async throws {
  let edition = Edition()
  let blocked = AsyncStream<Void>.makeStream()
  let stub = Stub { _, _ in
    Response(
      200,
      data: Data(
        """
        {"media_version_id":"\(edition.version)","track_ids":[]}
        """.utf8
      )
    )
  }
  let hearts = try PlaybackFavorites(api: Fixture.client(stub))
  hearts.wait = .zero
  hearts.sleepUntil = { _ in for await _ in blocked.stream { break } }
  var expired = false
  hearts.changed = { if $0 != nil { expired = true } }
  hearts.select(item: edition.item, version: edition.version, track: edition.first)
  hearts.set(true, for: try #require(hearts.target))
  try await eventually { expired }
  #expect(hearts.requested == nil && !hearts.writing)
  let requests = await stub.all().map(\.httpMethod)
  #expect(requests == ["GET"])
  hearts.reset()
}

@Test(arguments: ["direct", "remux", "transcode"])
@MainActor func onlineScrubbingReusesOnlySeekableAuthorizedItems(mode: String) async throws {
  let edition = Edition()
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") {
      return Response(201, data: edition.playback(at: 75_000, mode: mode, start: 75_000))
    }
    if path.hasSuffix("/playback") {
      struct Destination: Decodable { let position: Position; let ifTargetId: ReaderID? }
      let point: Destination = try Wire.decode(from: #require(request.httpBody))
      #expect(point.ifTargetId == nil)
      return Response(200, data: edition.playback(at: point.position.bookMs, start: 75_000))
    }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed", start: 75_000).utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder) }
  let output = OutputStub()
  let player = try ReaderPlayer(
    api: api,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files),
    output: output
  )
  player.play(PlayRequest(edition.item, title: "海岸"))
  await player.operation?.value
  let original = try #require(output.current)
  let path = "/api/v1/playback/sessions/\(edition.session)/playback"
  player.seek(85_200)
  #expect(output.seeks == 1 && output.loads == 1 && output.current != original)
  #expect(output.mediaMs == (mode == "transcode" ? 15_200 : 25_200))
  output.event?(original, .ended)
  #expect(player.positionMs == 85_200 && player.state == .playing)
  player.pause()
  player.seek(76_000)
  #expect(output.seeks == 2 && player.positionMs == 76_000 && player.state == .paused)
  #expect(await stub.count(path) == 0)
  player.resume()
  output.canSeek = false
  player.seek(82_000)
  await player.operation?.value
  #expect(output.loads == 2 && player.positionMs == 82_000 && player.state == .playing)
  output.canSeek = true
  player.seek(12_000)
  await player.operation?.value
  #expect(output.loads == 3 && output.seeks == 2 && player.track?.id == edition.first)
  do {
    let old = try #require(output.current)
    output.tick(59_000)
    #expect(output.upcoming != nil)
    player.seek(10_400)
    #expect(output.upcoming == nil && output.seeks == 3)
    output.event?(old, .ended)
    #expect(player.positionMs == 10_400 && output.advances == 0)
  }
  #expect(await stub.count(path) == 2)
  await player.shutDown()
}

@Test func introAndOutroUseCapturedChapterOffsetsAndRespectLimits() throws {
  let book = Edition()
  let layout: Timeline = try Wire.decode(from: Data(book.layout.utf8))
  let capture = try #require(SkipSample(timeline: layout, at: 68_597))
  #expect(capture.chapter == layout.sections[1])
  #expect(capture.elapsed == 8597 && capture.introSeconds == 8 && capture.outroSeconds == 82)
  #expect(capture.playsInFull(intro: 8, outro: 82))
  #expect(!capture.playsInFull(intro: 8, outro: 81))
  #expect(SkipSample(timeline: layout, at: 60_000)?.introSeconds == nil)
  #expect(SkipSample(timeline: layout, at: 60_000)?.outroSeconds == 90)
  #expect(SkipSample(timeline: layout, at: 150_000) == nil)
  let track = Track(trackId: book.first, ordinal: 1, offsetMs: 0, durationMs: 480_000, label: nil)
  let long = try Timeline(mediaVersionId: book.version, durationMs: track.durationMs, tracks: [track])
  #expect(SkipSample(timeline: long, at: 180_700)?.introSeconds == 180)
  #expect(SkipSample(timeline: long, at: 181_000)?.introSeconds == nil)
  #expect(SkipSample(timeline: long, at: 299_999)?.outroSeconds == nil)
  #expect(SkipSample(timeline: long, at: 300_000)?.outroSeconds == 180)
}
