import Foundation

/// A durable release instruction exists before the server can reserve a slot.
/// It changes from "cancel this exact creation" to "close this exact session"
/// atomically. A crash on either side of the response is recoverable.
actor PlaybackSessions {
  private enum Release: Codable, Equatable, Sendable {
    case cancel(key: ReaderID, body: Data)
    case close(session: ReaderID)
  }

  private static let file = "playback-releases.json"
  private let api: ReaderAPI
  private let files: DeviceFiles
  private var pending: [Release]
  private var current: ReaderID?
  private var opening: Release?
  private var cleanup: Task<Void, Error>?
  private var reservation: Task<PlaybackLease, Error>?
  private var retry: Task<Void, Never>?
  private var retryCount = 0
  private var shuttingDown = false

  init(api: ReaderAPI, files: DeviceFiles) throws {
    self.api = api
    self.files = files
    pending = try files.load(Self.file) ?? []
  }

  private func commit(_ next: [Release]) throws {
    try files.save(next, as: Self.file)
    pending = next
  }

  private func release(_ work: Release) async throws {
    switch work {
    case .close(let session):
      let lease: PlaybackLease = try await api.send(Request(.post, "playback/sessions/\(session)/close"))
      guard lease.sessionId == session, lease.deviceId == api.identity.deviceId, lease.state == .closed else {
        throw ReaderError.invalidResponse
      }
    case .cancel(let key, let body):
      try await api.perform(Request(.post, "playback/sessions/cancel-creation", body: body, key: key, status: 204))
    }
  }

  private func cleanUpPending() async throws {
    defer { cleanup = nil }
    for entry in pending {
      guard entry != opening else { continue }
      if case .close(let session) = entry, session == current { continue }
      do {
        try await release(entry)
      } catch ReaderError.server(404, _, _), ReaderError.server(403, "FORBIDDEN", _) {
        // Access may be restored later. Retain this instruction, but do not
        // block playback of an unrelated library the reader may still access.
        continue
      } catch ReaderError.server(_, "SESSION_CLOSED", _) {
        // The desired state is already established.
      }
      try commit(pending.filter { $0 != entry })
    }
  }

  /// Cleanup has its own lifetime. Cancelling a player preparation must not
  /// cancel the corresponding close or cancellation request.
  func recover() async throws {
    if let cleanup { return try await cleanup.value }
    let task = Task {
      do {
        try await cleanUpPending()
        retry?.cancel()
        retry = nil
        retryCount = 0
      } catch {
        if let failure = error as? ReaderError { scheduleRetry(failure) }
        throw error
      }
    }
    cleanup = task
    try await task.value
  }

  private func scheduleRetry(_ failure: ReaderError) {
    guard !shuttingDown, retry == nil, failure.canRetry || failure.retryDelay != nil else { return }
    let delay = failure.retryDelay ?? min(120, 4 << min(5, retryCount))
    retryCount += 1
    retry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      await self?.retryReleases()
    }
  }

  private func retryReleases() async {
    retry = nil
    if !shuttingDown { try? await recover() }
  }

  func shutdown() {
    shuttingDown = true
    retry?.cancel()
    retry = nil
  }

  func create(_ command: CreatePlayback) async throws -> Playback {
    if let reservation { _ = try? await reservation.value }
    return try await open(command)
  }

  /// A closed playback session can still accept history until its sync
  /// deadline. Preparing a downloaded copy never holds a slot for offline use.
  func reserveForOffline(_ command: CreatePlayback) async throws -> PlaybackLease {
    guard reservation == nil, current == nil, opening == nil else {
      throw ReaderError.explanation("请在停止在线播放后再准备离线同步。")
    }
    let task = Task {
      defer { reservation = nil }
      let lease = try await open(command).session
      try await close(lease.sessionId)
      return lease
    }
    reservation = task
    return try await task.value
  }

  private func open(_ command: CreatePlayback) async throws -> Playback {
    try await recover()
    try Task.checkCancellation()
    guard !shuttingDown, current == nil, opening == nil, api.identity.deviceId == command.deviceId else {
      throw ReaderError.explanation("正在切换播放，请稍后重试。")
    }
    let key = ReaderID()
    let body = try Wire.encode(command)
    let ticket = Release.cancel(key: key, body: body)
    try commit(pending + [ticket])
    opening = ticket
    let request = Request(.post, "playback/sessions", body: body, key: key, status: 201)
    var uncertain = false
    do {
      let result: Playback
      do {
        result = try await api.send(request)
      } catch let failure as ReaderError where failure.canRetry {
        // A definitive rejection of the retry cannot prove that the first
        // request never committed (a proxy may reject it before the handler).
        uncertain = true
        try await Task.sleep(for: .milliseconds(450))
        result = try await api.send(request)
      }
      try result.validate(
        device: command.deviceId,
        item: command.itemId,
        version: command.mediaVersionId,
        expected: command.startPosition
      )
      guard result.position == result.session.startPosition else { throw ReaderError.invalidResponse }
      try Task.checkCancellation()
      let session = result.session.sessionId
      try commit(pending.map { $0 == ticket ? .close(session: session) : $0 })
      current = session
      opening = nil
      return result
    } catch {
      opening = nil
      if !uncertain, case ReaderError.server(let status, _, _) = error,
        (400...499).contains(status) && status != 408
      {
        try commit(pending.filter { $0 != ticket })
      } else {
        // A cleanup already running may have skipped this in-flight creation.
        // Wait for it and make another pass with the ticket now eligible.
        if let cleanup { _ = try? await cleanup.value }
        try? await recover()
      }
      throw error
    }
  }

  func close(_ session: ReaderID) async throws {
    guard current == session else { return }
    current = nil
    if let cleanup { _ = try? await cleanup.value }
    try await recover()
  }
}
