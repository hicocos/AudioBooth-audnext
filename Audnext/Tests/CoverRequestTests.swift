import Foundation
import Testing

@testable import AudnextCore

@MainActor private func waitForCovers(_ ready: () -> Bool) async throws {
  for _ in 0..<500 {
    if ready() { return }
    try await Task.sleep(for: .milliseconds(4))
  }
  try #require(ready())
}

private func testCover() throws -> Cover {
  try #require(Cover(path: "/api/v1/media/\(ReaderID())/covers/\(ReaderID())"))
}

@Test @MainActor func coverSubscribersShareWorkAndOnlyTheLastCancellationStopsTheRequest() async throws {
  let pool = CoverRequests<Int>()
  let cover = try testCover()
  var calls = 0
  var cancelled = 0
  let fetch: CoverRequests<Int>.Load = { size in
    calls += 1
    do { try await Task.sleep(for: .seconds(10)) } catch {
      cancelled += 1
      throw error
    }
    return size
  }
  let nowPlaying = Task { try await pool.value(for: cover, size: 480, priority: .player, load: fetch) }
  try await waitForCovers { calls == 1 }
  let row = Task { try await pool.value(for: cover, size: 240, priority: .visible, load: fetch) }
  try await waitForCovers { pool.subscribers == 2 }
  row.cancel()
  await #expect(throws: CancellationError.self) { try await row.value }
  #expect(calls == 1 && cancelled == 0 && pool.subscribers == 1)
  nowPlaying.cancel()
  await #expect(throws: CancellationError.self) { try await nowPlaying.value }
  try await waitForCovers { cancelled == 1 }
  #expect(calls == 1 && pool.subscribers == 0)
}

@Test @MainActor func playerArtworkPromotesQueuedThumbnailAndOvertakesSpeculativeWork() async throws {
  let pool = CoverRequests<Int>(capacity: 1)
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let first = try testCover()
  let cover = try testCover()
  let other = try testCover()
  var order: [Int] = []
  let gateTask = Task {
    try await pool.value(for: first, size: 120, priority: .visible) { size in
      order.append(size)
      for await _ in gate.stream { break }
      return size
    }
  }
  try await waitForCovers { !order.isEmpty }
  let preload = Task {
    try await pool.value(for: other, size: 360, priority: .prefetch) { size in
      order.append(size); return size
    }
  }
  let row = Task {
    try await pool.value(for: cover, size: 240, priority: .visible) { size in
      order.append(size); return size
    }
  }
  try await waitForCovers { pool.subscribers == 3 }
  let player = Task {
    try await pool.value(for: cover, size: 480, priority: .player) { size in
      order.append(size); return size
    }
  }
  try await waitForCovers { pool.subscribers == 4 }
  #expect(order == [120])
  gate.continuation.finish()
  #expect(try await gateTask.value == 120)
  #expect(try await player.value == 480)
  #expect(try await row.value == 480)
  #expect(try await preload.value == 360)
  #expect(order == [120, 480, 360] && pool.subscribers == 0)
}

@Test @MainActor func clearingArtworkRetiresRunningAndQueuedJobsWithoutTouchingNewListeners() async throws {
  let pool = CoverRequests<String>(capacity: 1)
  let cover = try testCover()
  let other = try testCover()
  let first = Task {
    try await pool.value(for: cover, size: 480, priority: .player) { _ in
      try? await Task.sleep(for: .seconds(10))
      return "old"
    }
  }
  let queued = Task {
    try await pool.value(for: other, size: 120, priority: .prefetch) { _ in
      try? await Task.sleep(for: .seconds(10))
      return "queued"
    }
  }
  try await waitForCovers { pool.subscribers == 2 }
  pool.cancelAll()
  let latest = Task { try await pool.value(for: cover, size: 480, priority: .player) { _ in "new" } }
  await #expect(throws: CancellationError.self) { try await first.value }
  await #expect(throws: CancellationError.self) { try await queued.value }
  #expect(try await latest.value == "new" && pool.subscribers == 0)
}
