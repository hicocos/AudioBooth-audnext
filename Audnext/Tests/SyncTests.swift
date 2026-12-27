import Foundation
import Testing

@testable import AudnextCore

@Test @MainActor func lostReceiptAndColdStart() async throws {
  actor BatchLog {
    var last: Data?
    func save(_ body: Data) { last = body }
  }
  let log = BatchLog()
  let edition = Edition()
  let stub = Stub { request, _ in
    if request.httpMethod == "POST" {
      await log.save(try #require(request.httpBody))
      throw ReaderError.network
    }
    let saved = try #require(await log.last)
    let batch: Batch = try Wire.decode(from: saved)
    #expect(request.url?.path == "/api/v1/sync/batches/\(batch.batchId)")
    return try Edition.receipt(saved)
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let queue = try ProgressQueue(api: api, files: files)
  let lease = try edition.grant()
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  try queue.record(.listen, at: layout.position(at: 11_000), listenedMs: 5500, lease: lease, title: "海岸")
  await queue.flush(edition.branch)
  #expect(queue.pending == 1)
  let restored = try ProgressQueue(api: api, files: files)
  #expect(!restored.damaged)
  #expect(restored.pending == 1)
  await restored.flush(edition.branch)
  #expect(restored.pending == 0)
  #expect(await stub.count("/api/v1/sync/batches") == 1)
}

@Test func receiptsCannotClearLaterEvents() throws {
  let edition = Edition()
  var branch = ProgressBranch(lease: try edition.grant(), title: "海岸")
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  try branch.append(.listen, position: layout.position(at: 23_000), listenedMs: 23_000)
  let (batch, body) = try branch.prepare(limit: 8)
  try branch.append(.seek, position: layout.position(at: 4000), listenedMs: nil)
  let wrong: Receipt = try Wire.decode(from: Edition.receipt(body, badHash: true).data)
  #expect(throws: ReaderError.progress) { try branch.accept(wrong, submitted: batch, bytes: body) }
  #expect(branch.events.count == 2)
  let conflict = ReaderID()
  let pending: Receipt = try Wire.decode(from: Edition.receipt(body, conflict: conflict).data)
  try branch.accept(pending, submitted: batch, bytes: body)
  #expect(branch.events.map(\.sequence) == [2])
  #expect(branch.conflict == conflict)
  #expect(throws: ReaderError.progress) { try branch.prepare(limit: 100) }
  let resolution = Resolution(
    conflictId: conflict,
    state: .resolved,
    nextBaseRevision: 45,
    branchMode: .historyOnly,
    choice: .current,
    progress: ReadingProgress(itemId: edition.item, revision: 45, position: nil)
  )
  try branch.resolve(resolution)
  let (next, _) = try branch.prepare(limit: 8)
  #expect(next.baseRevision == 45)
  #expect(next.events[0].intervalStart == nil)
  #expect(next.events[0].listenedMs == nil)
}

@Test func compactOfflineIntervalsWithoutEditingFrozenPayloads() throws {
  let edition = Edition()
  let lease = try edition.grant()
  let layout: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  var branch = ProgressBranch(lease: lease, title: "海岸", offline: true)
  for ms: Int64 in [12_000, 24_000, 36_000] {
    try branch.append(.listen, position: layout.position(at: ms), listenedMs: 12_000, coalesce: true)
  }
  #expect(branch.events.count == 1)
  #expect(branch.events.first?.listenedMs == 36_000)
  let (batch, body) = try branch.prepare(limit: 8)
  try branch.append(.listen, position: layout.position(at: 48_000), listenedMs: 12_000, coalesce: true)
  #expect(branch.body == body)
  #expect(branch.events.count == 2)
  let receipt: Receipt = try Wire.decode(from: Edition.receipt(body).data)
  try branch.accept(receipt, submitted: batch, bytes: body)
  #expect(branch.events.first?.intervalStart?.bookMs == 36_000)
}
