import Foundation
import Testing

@testable import AudnextCore

@Test @MainActor func openingRequestsSkipSettingsBeforeTheDetailCompletes() async throws {
  let book = Edition()
  let gate = AsyncStream<Void>.makeStream()
  let started = AsyncStream<Void>.makeStream()
  let stub = Stub { request, _ in
    if request.url?.path.hasSuffix("/\(book.item)") == true {
      started.continuation.finish()
      for await _ in gate.stream { break }
      return Response(404)
    }
    return Response(404)
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let player = try ReaderPlayer(
    api: api,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files),
    output: OutputStub()
  )
  player.play(PlayRequest(book.item, title: "准备中"))
  for await _ in started.stream { break }
  for _ in 0..<100 {
    if await stub.all().count > 1 { break }
    try await Task.sleep(for: .milliseconds(4))
  }
  let paths = await stub.all().compactMap { $0.url?.path }
  gate.continuation.finish()
  await player.operation?.value
  #expect(paths.contains { $0.hasSuffix("/skip-settings") })
  #expect(!paths.contains { $0.hasSuffix("/sessions") })
  await player.shutDown()
}

@Test @MainActor func preparationShowsAHintButServerProgressWinsAndStaleDismissIsIgnored() async throws {
  let gate = AsyncStream<Void>.makeStream()
  let started = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(beforeFirstReservation: {
    started.continuation.finish()
    for await _ in gate.stream { break }
  })
  defer { rig.clean() }
  let player = rig.player
  let card = AlbumPreview(
    id: rig.edition.item,
    title: "海岸",
    version: rig.edition.version,
    duration: 150_000,
    position: 73_000
  )
  player.play(rig.whole, preview: card)
  #expect(player.preparingCard?.positionMs == 73_000 && player.positionMs == 0)
  let id = try #require(player.preparation?.id)
  for await _ in started.stream { break }
  #expect(player.preparingCard?.positionMs == 73_000 && player.current?.position == nil)
  player.pause()
  gate.continuation.finish()
  await player.operation?.value
  #expect(!player.wantsPlayback && player.state == .paused && rig.output.playRates.isEmpty)
  #expect(player.positionMs == 0 && player.preparingCard == nil && player.preparation != nil)
  player.resume()
  await player.operation?.value
  #expect(player.state == .playing && !player.cancelPreparation(id))
  #expect(player.positionMs == 0 && player.preparation == nil)
  await player.shutDown()
}

@Test @MainActor func cancellingWhileBufferingClosesTheSlotAndRestoresThePreviousSelection() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  rig.output.tick(12_500)
  player.pause()
  let previous = try #require(player.savedQueue)
  rig.output.startsImmediately = false
  player.play(rig.whole)
  await player.operation?.value
  let pending = try #require(player.preparation)
  let output = try #require(rig.output.current)
  #expect(player.hasSession && player.state == .buffering)
  #expect(player.cancelPreparation(pending.id))
  rig.output.event?(output, .playing)
  await player.operation?.value
  #expect(player.current == nil && player.state == .idle && !player.hasSession && !player.wantsPlayback)
  #expect(player.savedQueue == previous)
  #expect(try SavedPlaybackQueue.read(from: rig.files) == previous)
  #expect(await rig.requests.all().filter { $0.url?.path.hasSuffix("/close") == true }.count == 2)
  await player.shutDown()
}

@Test @MainActor func cancellingDuringReservationNeverStartsOrLeaksTheSession() async throws {
  let gate = AsyncStream<Void>.makeStream()
  let started = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(beforeFirstReservation: {
    started.continuation.finish()
    for await _ in gate.stream { break }
  })
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  for await _ in started.stream { break }
  let id = try #require(player.preparation?.id)
  #expect(player.cancelPreparation(id))
  gate.continuation.finish()
  await player.operation?.value
  #expect(player.state == .idle && rig.output.playRates.isEmpty && !player.hasSession && player.savedQueue == nil)
  #expect(await rig.requests.all().filter { $0.url?.path.hasSuffix("/cancel-creation") == true }.count == 1)
  #expect(!player.cancelPreparation(id))
  await player.shutDown()
}

@Test @MainActor func anotherTapImmediatelyReplacesTheOpeningCardAndIgnoresAnOlderCancel() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let other = ReaderID()
  let old = AlbumPreview(id: other, title: "甲", duration: 10_000, position: 9000)
  player.play(PlayRequest(other, title: "甲"), preview: old)
  let id = try #require(player.preparation?.id)
  player.play(rig.episodes[1], preview: old)
  #expect(!player.cancelPreparation(id))
  #expect(player.displayedTitle == rig.whole.title)
  #expect(player.preparingCard?.id == rig.edition.item && player.preparingCard?.positionMs == 60_000)
  #expect(player.preparingCard?.durationMs == nil && player.positionMs == 0)
  await player.operation?.value
  #expect(player.state == .playing && player.positionMs == 60_000)
  #expect(await rig.requests.all().filter { $0.url?.path.hasSuffix("/sessions") == true }.count == 1)
  await player.shutDown()
}
