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
