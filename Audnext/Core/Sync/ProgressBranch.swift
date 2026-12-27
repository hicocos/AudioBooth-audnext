import Foundation

/// One file per playback branch. The submitted bytes stay frozen while the
/// player appends later events, even across app upgrades and process death.
struct ProgressBranch: Codable, Sendable {
  struct Finish: Codable, Equatable, Sendable {
    let key: ReaderID
    let position: Position
    let expectedRevision: Int64
  }
  static let suffix = ".progress.json"
  let lease: PlaybackLease
  let title: String
  private(set) var offline: Bool
  private(set) var mode: PlaybackLease.BranchMode
  private(set) var base: Int64
  private(set) var next: Int64 = 1
  private(set) var last: Position
  private(set) var events: [PlaybackEvent] = []
  private(set) var body: Data?
  private(set) var conflict: ReaderID?
  private(set) var archived = false
  private(set) var finished = false
  private(set) var updatedAt = Date()
  var completion: Finish?
  var id: ReaderID { lease.branchId }
  var file: String { id.description + Self.suffix }
  var pending: Bool { !events.isEmpty || conflict != nil || completion != nil }
  var done: Bool { finished && !pending }

  init(lease: PlaybackLease, title: String, offline: Bool = false) {
    self.offline = offline
    self.lease = lease
    self.title = title
    mode = lease.branchMode
    base = lease.initialBaseRevision
    last = lease.startPosition
  }

  mutating func append(_ action: PlaybackAction, position: Position, listenedMs: Int64?, coalesce: Bool = false) throws
  {
    guard !finished, position.mediaVersionId == lease.mediaVersionId, (1..<9_007_199_254_740_991).contains(next)
    else { throw ReaderError.progress }
    if action == .listen {
      guard let listenedMs, (1...120_000).contains(listenedMs), position.bookMs > last.bookMs else {
        throw ReaderError.progress
      }
    } else if listenedMs != nil {
      throw ReaderError.progress
    }
    updatedAt = Date()
    // While disconnected, extend only the last unsent, continuous listening
    // interval. Never mutate a submitted batch, jump, pause or rate boundary.
    if coalesce, body == nil, action == .listen, let duration = listenedMs,
      let prior = events.last, prior.action == .listen, prior.position == last,
      let heard = prior.listenedMs, let start = prior.intervalStart, heard > 0, heard <= 120_000 - duration
    {
      let before = Double(last.bookMs - start.bookMs) / Double(heard)
      let after = Double(position.bookMs - last.bookMs) / Double(duration)
      if abs(before - after) < 0.02 {
        events[events.count - 1] = PlaybackEvent(
          eventId: prior.eventId,
          deviceId: lease.deviceId,
          sessionId: lease.sessionId,
          itemId: lease.itemId,
          mediaVersionId: lease.mediaVersionId,
          sequence: prior.sequence,
          position: position,
          clientAt: updatedAt.ISO8601Format(),
          action: .listen,
          intervalStart: start,
          listenedMs: heard + duration
        )
        last = position
        return
      }
    }
    events.append(
      PlaybackEvent(
        eventId: ReaderID(),
        deviceId: lease.deviceId,
        sessionId: lease.sessionId,
        itemId: lease.itemId,
        mediaVersionId: lease.mediaVersionId,
        sequence: next,
        position: position,
        clientAt: updatedAt.ISO8601Format(),
        action: action,
        intervalStart: action == .listen ? last : nil,
        listenedMs: listenedMs
      )
    )
    last = position
    next += 1
    if action == .stop && !offline { finished = true }
  }

  func validate(device: ReaderID) throws {
    if let completion {
      guard completion.position == last, completion.position.bookMs > 0, !completion.key.isEmpty,
        (0...9_007_199_254_740_991).contains(completion.expectedRevision)
      else { throw ReaderError.progress }
    }
    guard !id.isEmpty, lease.deviceId == device, base >= 0, next > Int64(events.count),
      next <= 9_007_199_254_740_991, last.mediaVersionId == lease.mediaVersionId
    else { throw ReaderError.progress }
    for (offset, event) in events.enumerated() {
      guard event.sequence == next - Int64(events.count - offset), event.sessionId == lease.sessionId,
        event.itemId == lease.itemId, event.mediaVersionId == lease.mediaVersionId, event.deviceId == device,
        event.position.mediaVersionId == lease.mediaVersionId
      else { throw ReaderError.progress }
    }
    if let body {
      let batch = try Wire.decode(Batch.self, from: body)
      guard batch.branchId == id, batch.baseRevision == base, !batch.events.isEmpty,
        events.starts(with: batch.events)
      else { throw ReaderError.progress }
    }
  }

  mutating func retainForOffline() throws {
    guard !finished, !archived, mode == .progress else { throw ReaderError.progress }
    offline = true
  }

  mutating func finish() { finished = true }
  mutating func archive() { archived = true; completion = nil }

  mutating func prepare(limit: Int) throws -> (Batch, Data) {
    guard !archived, conflict == nil, !events.isEmpty else { throw ReaderError.progress }
    if let body { return (try Wire.decode(from: body), body) }
    guard lease.syncDeadlineAt > Date() else { throw ReaderError.server(410, "SYNC_WINDOW_EXPIRED") }
    let batchId = ReaderID()
    var count = min(events.count, min(100, max(1, limit)))
    while true {
      let batch = Batch(batchId: batchId, branchId: id, baseRevision: base, events: Array(events.prefix(count)))
      let bytes = try Wire.encode(batch)
      if bytes.count <= 4096 || count == 1 {
        body = bytes
        return (batch, bytes)
      }
      count /= 2
    }
  }

  /// Only a definitive too-large response permits replacing a saved batch.
  mutating func splitRejectedBatch() { body = nil }

  mutating func accept(_ receipt: Receipt, submitted: Batch, bytes: Data) throws {
    guard body == bytes, id == submitted.branchId, base == submitted.baseRevision, events.starts(with: submitted.events)
    else { throw ReaderError.progress }
    try receipt.verify(submitted, body: bytes)
    body = nil
    events.removeFirst(submitted.events.count)
    if let revision = receipt.nextBaseRevision { base = revision }
    conflict = receipt.conflictId
    if receipt.outcome == .historyOnly { mode = .historyOnly; completion = nil }
  }

  mutating func resolve(_ resolution: Resolution) throws {
    guard conflict == resolution.conflictId, resolution.state == .resolved, resolution.nextBaseRevision >= 0,
      resolution.progress.itemId == lease.itemId,
      resolution.branchMode == (resolution.choice == .branch ? .progress : .historyOnly)
    else { throw ReaderError.progress }
    mode = resolution.branchMode
    if mode != .progress { completion = nil }
    base = resolution.nextBaseRevision
    conflict = nil
  }
}
