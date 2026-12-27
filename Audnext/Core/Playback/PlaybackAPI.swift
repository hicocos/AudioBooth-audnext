import Foundation

extension ReaderAPI {
  func target(
    for lease: PlaybackLease,
    at position: Position,
    ifCurrent: ReaderID? = nil,
    forceHLS: Bool = false
  ) async throws -> Playback {
    struct Target: Encodable {
      let position: Position
      let ifTargetId: ReaderID?
      let forceTranscode: Bool?
    }
    let adaptive = lease.trackSelection == true
    let target = Target(
      position: position,
      ifTargetId: adaptive ? ifCurrent : nil,
      forceTranscode: adaptive && forceHLS ? true : nil
    )
    let path = "playback/sessions/\(lease.sessionId)/playback"
    let selected: Playback = try await idempotent(Request(.post, path, body: Wire.encode(target), key: ReaderID()))
    try selected.validate(
      device: identity.deviceId,
      item: lease.itemId,
      version: lease.mediaVersionId,
      expected: position
    )
    guard selected.session.matches(lease) else { throw ReaderError.invalidResponse }
    return selected
  }

  func ready(_ first: Playback) async throws -> Playback {
    var current = first
    let lease = first.session
    let path = "playback/sessions/\(lease.sessionId)/playback"
    while current.state == .preparing {
      guard let delay = current.retryAfterSeconds, (1...300).contains(delay) else { throw ReaderError.invalidResponse }
      try await Task.sleep(for: .seconds(delay))
      current = try await get(path, query: ["target_id": first.targetId.description])
      try current.validate(
        device: identity.deviceId,
        item: lease.itemId,
        version: lease.mediaVersionId,
        expected: first.position
      )
      guard current.targetId == first.targetId, current.session.matches(lease) else {
        throw ReaderError.server(409, "PLAYBACK_TARGET_CHANGED")
      }
    }
    guard current.session.state == .active else { throw ReaderError.server(409, "SESSION_SUSPENDED") }
    return current
  }

  func renew(_ lease: PlaybackLease) async throws -> PlaybackLease {
    let renewed: PlaybackLease = try await idempotent(
      Request(.post, "playback/sessions/\(lease.sessionId)/renew", key: ReaderID())
    )
    guard renewed.matches(lease), renewed.state == .active, renewed.activeUntil > Date() else {
      throw ReaderError.server(409, "SESSION_CLOSED")
    }
    return renewed
  }
}
