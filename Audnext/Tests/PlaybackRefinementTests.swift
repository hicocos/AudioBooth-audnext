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
