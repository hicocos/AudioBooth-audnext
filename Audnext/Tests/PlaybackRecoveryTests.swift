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
