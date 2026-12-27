import Foundation

extension ReaderAPI {
  func submit(_ batch: Batch, body: Data, lease: PlaybackLease, recovering: Bool) async throws -> Receipt {
    let receipt: Receipt
    if recovering {
      do {
        receipt = try await get("sync/batches/\(batch.batchId)")
      } catch ReaderError.server(404, _, _) {
        // A missing receipt also means the reader may have lost access.
        // Recheck the original device, book and branch before retransmitting.
        let remote: PlaybackLease = try await get("playback/sessions/\(lease.sessionId)")
        guard remote.matches(lease), remote.deviceId == identity.deviceId else { throw ReaderError.progress }
        receipt = try await send(Request(.post, "sync/batches", body: body))
      }
    } else {
      receipt = try await send(Request(.post, "sync/batches", body: body))
    }
    try receipt.verify(batch, body: body)
    return receipt
  }

  func conflicts(cursor: String? = nil) async throws -> Page<SyncConflict> {
    try await page("sync/conflicts", query: ["state": "pending"], cursor: cursor)
  }

  func conflict(_ id: ReaderID) async throws -> SyncConflict {
    let conflict: SyncConflict = try await get("sync/conflicts/\(id)")
    guard conflict.id == id, conflict.current.itemId == conflict.itemId else { throw ReaderError.invalidResponse }
    return conflict
  }

  func resolve(
    _ conflict: SyncConflict,
    choice: Resolution.Choice,
    at position: Position? = nil
  ) async throws -> Resolution {
    struct Resolve: Encodable {
      let choice: Resolution.Choice
      let expectedRevision: Int64
      let expectedMediaVersionId: ReaderID
      let position: Position?
    }
    guard conflict.state == .pending, let version = conflict.currentMediaVersionId,
      (choice == .position) == (position != nil), position == nil || position?.mediaVersionId == version
    else { throw ReaderError.server(409, "MEDIA_VERSION_CHANGED") }
    let body = try Wire.encode(
      Resolve(
        choice: choice,
        expectedRevision: conflict.current.revision,
        expectedMediaVersionId: version,
        position: position
      )
    )
    let result: Resolution = try await idempotent(
      Request(.post, "sync/conflicts/\(conflict.id)/resolve", body: body, key: ReaderID())
    )
    guard result.state == .resolved, result.conflictId == conflict.id, result.choice == choice,
      result.progress.itemId == conflict.itemId, result.nextBaseRevision >= 0,
      result.branchMode == (choice == .branch ? .progress : .historyOnly)
    else { throw ReaderError.progress }
    return result
  }
}
