import Foundation

enum PlaybackAction: String, Codable, Sendable {
  case play, pause, seek, stop, listen
}

struct PlaybackEvent: Codable, Equatable, Sendable {
  let eventId: ReaderID
  let deviceId: ReaderID
  let sessionId: ReaderID
  let itemId: ReaderID
  let mediaVersionId: ReaderID
  let sequence: Int64
  let position: Position
  let clientAt: String
  let action: PlaybackAction
  let intervalStart: Position?
  let listenedMs: Int64?
}

struct Batch: Codable, Sendable {
  let batchId: ReaderID
  let branchId: ReaderID
  let baseRevision: Int64
  let events: [PlaybackEvent]
}

struct Receipt: Decodable, Sendable {
  enum Outcome: String, Decodable, Sendable {
    case applied
    case historyOnly = "history_only"
    case conflictPending = "conflict_pending"
  }
  let batchId: ReaderID
  let branchId: ReaderID
  let requestSha256: String
  let durable: Bool
  let baseRevision: Int64
  let acceptedThroughSequence: Int64
  let eventIds: [ReaderID]
  let outcome: Outcome
  let nextBaseRevision: Int64?
  let conflictId: ReaderID?

  func verify(_ batch: Batch, body: Data) throws {
    guard durable, !batch.events.isEmpty, batch.batchId == batchId, batch.branchId == branchId,
      batch.baseRevision == baseRevision, acceptedThroughSequence == batch.events.last?.sequence,
      eventIds == batch.events.map(\.eventId), Wire.digest(body) == requestSha256
    else { throw ReaderError.progress }
    switch outcome {
    case .applied, .historyOnly:
      guard let nextBaseRevision, nextBaseRevision >= 0, conflictId == nil else { throw ReaderError.progress }
    case .conflictPending:
      guard nextBaseRevision == nil, let conflictId, !conflictId.isEmpty else { throw ReaderError.progress }
    }
  }
}

struct SyncConflict: Decodable, Identifiable, Sendable {
  enum State: String, Decodable, Sendable { case pending, resolved }
  let conflictId: ReaderID
  let branchId: ReaderID
  let itemId: ReaderID
  let state: State
  let branchPosition: Position
  let current: ReadingProgress
  let currentMediaVersionId: ReaderID?
  let resolution: Resolution?
  var id: ReaderID { conflictId }
}

struct Resolution: Decodable, Sendable {
  enum Choice: String, Codable, Sendable { case current, branch, position }
  let conflictId: ReaderID
  let state: SyncConflict.State
  let nextBaseRevision: Int64
  let branchMode: PlaybackLease.BranchMode
  let choice: Choice
  let progress: ReadingProgress
}
