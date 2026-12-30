import Foundation
import Testing

@testable import AudnextCore

@Test(arguments: ["denied", "buffering", "pause", "quit", "lateFailure", "cancel", "success"])
@MainActor func anUnheardReplacementCannotEraseTheLastPlayableQueue(_ action: String) async throws {
  let rig = try PlaybackRig(firstOpenDenied: action == "denied")
  defer { rig.clean() }
  let player = rig.player
  let old = SavedPlaybackQueue(rig.episodes[0], following: [rig.episodes[1]], cursor: rig.layout.position(at: 18_423))
  try rig.files.save(old, as: SavedPlaybackQueue.file)
  player.restoreQueue(from: rig.files)
  rig.output.startsImmediately = false
  player.play(rig.whole)
  await player.operation?.value
  if action == "denied" {
    guard case .failed = player.state else { Issue.record("The quota response must fail"); return }
  } else {
    let pending = try #require(player.preparation)
    let id = try #require(rig.output.current)
    switch action {
    case "pause": player.pause()
    case "quit": await player.shutDown()
    case "lateFailure": player.fail(ReaderError.unavailable)
    case "cancel": #expect(player.cancelPreparation(pending.id))
    case "success": player.receive(.playing, id: id)
    default: break
    }
  }
  let saved = try SavedPlaybackQueue.read(from: rig.files)
  if action == "success" {
    #expect(saved?.current == rig.whole)
    #expect(saved?.following.isEmpty == true)
  } else {
    #expect(saved == old)
    #expect(player.savedQueue == old)
  }
  await player.shutDown()
}

@Test @MainActor func changingSelectionWhilePreparingNeverWritesAnUnverifiedPosition() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  rig.output.tick(12_300)
  player.pause()
  let before = try #require(player.savedQueue)
  rig.output.startsImmediately = false
  player.play(rig.whole)
  player.play(rig.episodes[1])
  await player.operation?.value
  let id = try #require(player.preparation?.id)
  #expect(try SavedPlaybackQueue.read(from: rig.files) == before)
  #expect(player.cancelPreparation(id))
  await player.operation?.value
  #expect(try SavedPlaybackQueue.read(from: rig.files) == before)
  await player.shutDown()
}

@Test(arguments: [true, false]) @MainActor
func aCancelledInitialSeekNeverEntersTheJournal(_ play: Bool) async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.progress.connected = false
  rig.output.startsImmediately = false
  player.play(rig.whole)
  await player.operation?.value
  player.pause()
  player.userSeek(4_400)
  player.userSeek(8_800)
  let id = try #require(player.preparation?.id)
  #expect(player.progress.branches.isEmpty && player.savedQueue == nil)
  if play {
    player.resume()
    await player.operation?.value
    let output = try #require(rig.output.current)
    player.receive(.playing, id: output)
    let branch = try #require(player.progress.branches[rig.edition.branch])
    #expect(branch.events.map(\.action) == [.seek, .play])
    #expect(branch.events.allSatisfy { $0.position.bookMs == 8_800 })
  } else {
    #expect(player.cancelPreparation(id))
    await player.operation?.value
    #expect(player.progress.branches.isEmpty && player.savedQueue == nil)
  }
  await player.shutDown()
}

@Test @MainActor func deletingADownloadDuringBufferingDoesNotResurrectItOnCancel() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  let prior = PlayRequest(ReaderID(), title: "另一册")
  let downloaded = rig.episodes[0].onDevice(rig.edition.version)
  let old = SavedPlaybackQueue(prior, following: [downloaded, rig.episodes[1]], cursor: nil)
  try rig.files.save(old, as: SavedPlaybackQueue.file)
  player.restoreQueue(from: rig.files)
  rig.output.startsImmediately = false
  player.play(rig.whole)
  await player.operation?.value
  let id = try #require(player.preparation?.id)
  player.removeDownloadedEntries(rig.edition.version)
  #expect(player.cancelPreparation(id))
  await player.operation?.value
  let saved = try #require(try SavedPlaybackQueue.read(from: rig.files))
  #expect(saved == player.savedQueue && saved.current == prior && saved.following == [rig.episodes[1]])
  await player.shutDown()
}

@Test(arguments: ["restore", "one", "minutes", "off"])
@MainActor func undoQueueRestoresOnlyTheTimerItShortened(_ action: String) async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  player.setSleep(chapters: 2)
  let anchor = try #require(player.queueAnchor)
  let edit = try #require(player.clearUpcoming(at: anchor))
  #expect(player.sleep == .episodes(1))
  switch action {
  case "one": player.setSleep(chapters: 1)
  case "minutes": player.setSleep(minutes: 15)
  case "off": player.cancelSleep()
  default: break
  }
  let chosen = player.sleep
  player.undoQueueEdit(edit)
  #expect(player.queue == [rig.episodes[1]])
  #expect(player.sleep == (action == "restore" ? .episodes(2) : chosen))
  await player.shutDown()
}

@Test(arguments: ["detail", "session", "pause", "bookmark", "disabled", "version", "denied", "expired", "forced"])
@MainActor func losingTheNetworkWhileOpeningCanContinueOnTheMatchingDownload(_ scenario: String) async throws {
  let edition = Edition()
  var initial = try authorizedBook(edition)
  if scenario == "expired" { initial.checkedAt = Date().addingTimeInterval(-32 * 86_400) }
  let copy = initial
  let ready = AsyncStream<Void>.makeStream()
  let release = AsyncStream<Void>.makeStream()
  defer { release.continuation.finish() }
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if let index = copy.manifest.files.firstIndex(where: { $0.url == path }) {
      let file = copy.manifest.files[index]
      return Response(206, data: Data([UInt8(index + 1)]), etag: file.etag, contentRange: "bytes 0-0/1")
    }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/cancel-creation") { return Response(204) }
    if path.hasSuffix("/\(edition.item)") && scenario == "session" {
      return Response(200, data: try Wire.encode(copy.book))
    }
    ready.continuation.finish()
    for await _ in release.stream { break }
    if scenario == "denied" { return Response(403) }
    throw ReaderError.network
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
  try downloads.savePosition(copy.manifest.timeline.position(at: 17_528), synced: false)
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
  player.restoreQueue(from: files)
  let hint = AlbumPreview(
    id: edition.item,
    title: "海岸",
    version: scenario == "version" ? ReaderID() : edition.version,
    position: 5_100
  )
  let point = scenario == "bookmark" ? copy.manifest.timeline.position(at: 68_888) : nil
  let entry = PlayRequest(edition.item, title: "海岸", position: point, stream: scenario == "forced" ? .hls : nil)
  let next = PlayRequest(ReaderID(), title: "次日")
  player.switchOnDisconnect = scenario != "disabled"
  player.play(entry, then: [next], preview: hint)
  for await _ in ready.stream { break }
  if scenario == "pause" { player.pause() }
  downloads.connectivity(false, permitsDownloads: true)
  player.networkAvailable = false
  progress.connected = false
  await api.setConnectivity(false)
  release.continuation.finish()
  await player.operation?.value
  await player.operation?.value
  if scenario == "pause" {
    #expect(player.state == .paused && output.playRates.isEmpty)
    player.resume()
    await player.operation?.value
  }
  if ["detail", "session", "pause", "bookmark"].contains(scenario) {
    #expect(player.state == .playing && !player.waitingForConnection && player.offline?.version == edition.version)
    #expect(player.positionMs == (point?.bookMs ?? 17_528))
    #expect(output.playRates == [1] && player.queue == [next])
  } else {
    #expect(player.offline == nil && output.playRates.isEmpty)
    if scenario == "denied" {
      if case .failed = player.state {} else { Issue.record("Do not wait for a connection after a refusal") }
    } else {
      #expect(player.waitingForConnection)
    }
  }
  await player.shutDown()
  await downloads.shutdown()
}

@Test @MainActor func manuallySkippingToTheLastEpisodeAlsoShortensTheTimer() async throws {
  let rig = try PlaybackRig()
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  await player.operation?.value
  player.setSleep(chapters: 2)
  player.next()
  await player.operation?.value
  #expect(player.sleep == .episodes(1))
  rig.output.tick(90_000)
  #expect(player.state == .paused && player.sleep == nil)
  await player.shutDown()
}

@Test @MainActor func failedReservationDoesNotEnableRelativeSeeksFromThePlaceholder() async throws {
  let rig = try PlaybackRig(firstOpenDenied: true)
  defer { rig.clean() }
  let player = rig.player
  player.play(rig.whole)
  await player.operation?.value
  guard case .failed = player.state else { Issue.record("Expected a rejected session"); return }
  #expect(player.seekScope == nil && player.sleepChapterLimit == 0 && !player.canPrevious && !player.canNext)
  player.handle(.move(15_000))
  #expect(player.pausedSeek == nil && player.returnPoint == nil)
  player.resume()
  await player.operation?.value
  #expect(player.state == .playing && player.positionMs == 62_000 && player.seekScope != nil)
  await player.shutDown()
}

@Test(arguments: [true, false]) @MainActor
func aTimerSurvivesAnInterruptedReservationButEndsOnASeparateSelection(_ retry: Bool) async throws {
  let gate = AsyncStream<Void>.makeStream()
  let started = AsyncStream<Void>.makeStream()
  let rig = try PlaybackRig(beforeFirstReservation: {
    started.continuation.finish()
    for await _ in gate.stream { break }
  })
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { gate.continuation.finish(); rig.clean(); defaults.removePersistentDomain(forName: suite) }
  let player = rig.player
  player.settings = ReaderSettings(scope: "sleep", store: defaults)
  player.play(rig.episodes[0], then: [rig.episodes[1]])
  for await _ in started.stream { break }
  player.setSleep(chapters: 2)
  #expect(player.sleep == .episodes(2))
  if retry {
    player.networkAvailable = false
    player.suspendLocalNetwork()
    gate.continuation.finish()
    await player.operation?.value
    #expect(player.waitingForConnection && !player.hasSession)
    player.networkAvailable = true
    player.reconnect()
  } else {
    gate.continuation.finish()
  }
  await player.operation?.value
  #expect(player.state == .playing && player.sleep == .episodes(2) && player.sleepOrigin != nil)
  player.play(rig.whole)
  await player.operation?.value
  #expect(player.sleep == nil && player.sleepOrigin == nil && player.bedtimeHeard.isEmpty)
  await player.shutDown()
}

@Test(arguments: ["failure", "stop", "retry", "released"])
@MainActor func closingAnUnplayedBookRestoresThePreviousListWithoutARestart(_ action: String) async throws {
  let rig = try PlaybackRig(firstOpenDenied: action != "released")
  defer { rig.clean() }
  let player = rig.player
  let old = SavedPlaybackQueue(rig.episodes[0], following: [rig.episodes[1]], cursor: rig.layout.position(at: 18_423))
  try rig.files.save(old, as: SavedPlaybackQueue.file)
  player.restoreQueue(from: rig.files)
  rig.output.startsImmediately = false
  player.play(rig.whole)
  let id = try #require(player.preparation?.id)
  await player.operation?.value
  if action == "released" {
    player.pause()
    player.releasePausedSession()
    await player.operation?.value
  }
  if action == "retry" {
    player.resume()
    await player.operation?.value
    #expect(!player.cancelPreparation(id))
    #expect(player.current?.id == rig.whole.id)
    #expect(player.cancelPreparation(try #require(player.preparation?.id)))
  } else if action == "stop" {
    player.stop()
  } else {
    #expect(player.cancelPreparation(id))
  }
  #expect(player.current == nil && player.state == .idle && player.savedQueue == old)
  #expect(try SavedPlaybackQueue.read(from: rig.files) == old)
  await player.shutDown()
}
