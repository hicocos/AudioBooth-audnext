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

@Test(arguments: ["confirmed", "manualChange", "newPosition", "newRevision", "replayed", "manualCancel", "conflict"])
@MainActor func completedBooksRequireAnAcknowledgedUnchangedEnd(scenario: String) async throws {
  let book = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(book.layout.utf8))
  let lease = try book.grant()
  let last = timeline.position(at: timeline.durationMs)
  let pendingConflict = ReaderID()
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/sync/batches") {
      return try Edition.receipt(#require(request.httpBody), conflict: scenario == "conflict" ? pendingConflict : nil)
    }
    if path.hasSuffix("/completion") {
      if request.httpMethod == "PUT" {
        #expect(scenario == "confirmed")
        return Response(200, data: try Wire.encode(Completion(itemId: book.item, revision: 3, completed: true)))
      }
      let current = Completion(itemId: book.item, revision: scenario == "manualChange" ? 3 : 2, completed: false)
      return Response(200, data: try Wire.encode(current))
    }
    if path.hasSuffix("/progress") {
      let position = scenario == "newPosition" ? timeline.position(at: 10_000) : last
      let state = ReadingProgress(itemId: book.item, revision: scenario == "newRevision" ? 9 : 8, position: position)
      return Response(200, data: try Wire.encode(state))
    }
    throw ReaderError.invalidResponse
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let queue = try ProgressQueue(api: api, files: files)
  queue.connected = false
  try queue.record(.stop, at: last, lease: lease, title: "听完测试", offline: true, finishWithRevision: 2)
  let key = try #require(queue.branches[lease.branchId]?.completion?.key)
  queue.cancel()
  let restored = try ProgressQueue(api: api, files: files)
  #expect(restored.pendingFinishes == 1)
  if scenario == "replayed" {
    try restored.record(.play, at: timeline.position(at: 0), lease: lease, title: "听完测试", offline: true)
  }
  if scenario == "manualCancel" { try restored.cancelFinishes(item: book.item) }
  await restored.flush(lease.branchId)
  let requests = await stub.all()
  let puts = requests.filter { $0.httpMethod == "PUT" }
  #expect(puts.count == (scenario == "confirmed" ? 1 : 0))
  #expect(requests.first?.url?.path.hasSuffix("/sync/batches") == true)
  if scenario == "confirmed" {
    #expect(puts.first?.value(forHTTPHeaderField: "Idempotency-Key") == key.description)
    #expect(restored.completions[book.item]?.completed == true)
  }
  #expect(restored.pendingFinishes == (scenario == "conflict" ? 1 : 0))
  #expect(restored.problems.isEmpty)
  restored.cancel()
}

@Test(arguments: ["manual", "network", "server"])
@MainActor func progressRetryHonorsOnlyServerDelaysOnUserRequest(reason: String) async throws {
  actor SavedRequest {
    var data: Data?
    func save(_ body: Data) { data = body }
  }
  let log = SavedRequest()
  let book = Edition()
  let lease = try book.grant()
  let stub = Stub { request, _ in
    if request.httpMethod == "POST" {
      await log.save(try #require(request.httpBody))
      if reason == "server" { return Response(503, retryAfter: 600) }
      throw ReaderError.network
    }
    let bytes = try #require(await log.data)
    let batch: Batch = try Wire.decode(from: bytes)
    #expect(request.url?.path.hasSuffix("/sync/batches/\(batch.batchId)") == true)
    return try Edition.receipt(bytes)
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let queue = try ProgressQueue(api: api, files: files)
  defer { queue.cancel() }
  try queue.record(.stop, at: lease.startPosition, lease: lease, title: "断线恢复")
  await queue.flush(book.branch)
  await queue.flush(book.branch)
  #expect(await stub.all().count == 1)
  #expect(queue.pending == 1)
  if reason == "network" {
    queue.connected = false
    queue.retryAll(immediate: true)
    queue.connected = true
    queue.retryAll(immediate: true)
    await queue.flush(book.branch)
  } else {
    await queue.flush(book.branch, immediate: true)
  }
  #expect(await stub.all().count == (reason == "server" ? 1 : 2))
  #expect(queue.pending == (reason == "server" ? 1 : 0))
  #expect(queue.problems.isEmpty == (reason != "server"))
}

@Test(arguments: [false, true])
@MainActor func bookmarkRetryRetainsItsIdempotencyKey(serverDelay: Bool) async throws {
  let book = Edition()
  let saved = Bookmark(
    bookmarkId: ReaderID(),
    itemId: book.item,
    revision: 1,
    position: try book.grant().startPosition,
    note: "听到这里",
    updatedAt: Date()
  )
  let stub = Stub { _, count in
    if serverDelay { return Response(429, retryAfter: 60) }
    if count < 3 { throw ReaderError.network }
    return Response(201, data: try Wire.encode(saved))
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let downloads = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  downloads.connectivity(true, permitsDownloads: true)
  let notes = try BookmarkOutbox(api: api, files: files, downloads: downloads)
  defer { notes.stop() }
  let detail: BookDetail = try Wire.decode(from: book.detail)
  let confirmed = try await notes.create(book: detail, point: saved.position, note: saved.note)
  #expect(!confirmed)
  let draft = try #require(notes.pending.first)
  #expect(notes.isWaiting(draft) == serverDelay)
  await notes.retry(draft)
  #expect(notes.pending.count == (serverDelay ? 1 : 0))
  let calls = await stub.all()
  #expect(calls.count == (serverDelay ? 1 : 3))
  #expect(calls.allSatisfy { $0.value(forHTTPHeaderField: "Idempotency-Key") == draft.id.description })
}
