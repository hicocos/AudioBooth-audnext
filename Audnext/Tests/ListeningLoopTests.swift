import Foundation
import Testing

@testable import AudnextCore

@Test func repeatIntervalAndCountStayInBounds() throws {
  let bounds: ClosedRange<Int64> = 8_000...30_000
  #expect(ListeningLoop(start: 2_000, end: 18_000, count: 2, in: bounds) == nil)
  #expect(ListeningLoop(start: 8_000, end: 30_001, count: 3, in: bounds) == nil)
  #expect(ListeningLoop(start: 8_000, end: 9_999, count: 2, in: bounds) == nil)
  #expect(ListeningLoop(start: 8_000, end: 10_000, count: -1, in: bounds) == nil)
  for times in [2, 3, 5, 10] {
    var loop = try #require(ListeningLoop(start: 8_000, end: 10_000, count: times, in: bounds))
    for expected in 2...times {
      loop = try #require(loop.next)
      #expect(loop.pass == expected)
    }
    #expect(loop.next == nil)
  }
  var forever = try #require(ListeningLoop(start: 8_000, end: 30_000, count: 0, in: bounds))
  for _ in 0..<100 { forever = try #require(forever.next) }
  #expect(forever.pass == 101)
}

@Test @MainActor func repeatKeepsTimedSleepAndReleasesTheLastPass() async throws {
  let edition = Edition()
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: edition.detail) }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/playback") {
      struct Target: Decodable { let position: Position }
      let target: Target = try Wire.decode(from: #require(request.httpBody))
      return Response(200, data: edition.playback(at: target.position.bookMs))
    }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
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
  let book = PlayRequest(edition.item, title: "海岸")
  player.play(book)
  await player.operation?.value
  let scope = try #require(player.repeatScope)
  player.pause()
  player.setSleep(minutes: 10)
  let countdown = try #require(player.sleep)
  try player.startLoop(from: 5000, to: 10000, count: 3, for: scope)
  #expect(player.state == .playing && player.positionMs == 5000 && output.limit == 10000)
  #expect(player.sleep == countdown)
  let first = try #require(output.current)
  output.tick(10_000)
  #expect(player.loop?.pass == 2 && player.positionMs == 5_000 && output.limit == 10_000)
  output.event?(first, .ended)
  #expect(player.loop?.pass == 2)
  let second = try #require(output.current)
  // A late notification can reach the new observer on the same item
  // while the second pass is still seeking back to its start.
  output.mediaMs = nil
  output.event?(second, .ended)
  #expect(player.loop?.pass == 2 && player.positionMs == 5_000 && !player.waitingForConnection)
  #expect(player.recoveryCount == 0 && output.current == second)
  output.tick(9_998)
  output.event?(second, .ended)
  #expect(player.loop?.pass == 3 && output.limit == nil)
  output.tick(10_200)
  #expect(player.loop == nil && player.positionMs == 10_200 && player.state == .playing)
  #expect(player.sleep == countdown && output.loads == 1 && output.seeks == 3)
  player.setSleep(chapters: 1)
  try player.startLoop(from: 4_000, to: 10_000, count: 0, for: scope)
  #expect(player.sleep == nil && output.limit == 10_000)
  player.seek(8_000)
  #expect(player.loop != nil)
  player.seek(10_000)
  #expect(player.loop == nil && output.limit == nil)
  try player.startLoop(from: 4_000, to: 10_000, count: 0, for: scope)
  player.setSleep(chapters: 1)
  #expect(player.loop == nil && output.limit == nil)
  try player.startLoop(from: 4_000, to: 10_000, count: 0, for: scope)
  player.setSleep(minutes: 1)
  player.timerExpired()
  #expect(player.loop == nil && player.state == .paused)
  player.play(book, then: [])
  #expect(throws: ReaderError.self) { try player.startLoop(from: 10_000, to: 20_000, count: 2, for: scope) }
  let updated = try #require(player.repeatScope)
  // The user's interval is exact even across a normal intro/outro boundary.
  player.skip = SkipSettings(itemId: edition.item, revision: 1, introSeconds: 10, outroSeconds: 10)
  try player.startLoop(from: 49_000, to: 65_000, count: 2, for: updated)
  output.tick(52_000)
  #expect(player.positionMs == 52_000)
  output.tick(60_000)
  await player.operation?.value
  #expect(player.positionMs == 60_000 && output.limit == 5_000)
  output.tick(5_000)
  await player.operation?.value
  #expect(player.positionMs == 49_000 && player.loop?.pass == 2)
  output.tick(60_000)
  await player.operation?.value
  output.tick(5_100)
  #expect(player.positionMs == 65_100 && player.loop == nil)
  await player.shutDown()
}
