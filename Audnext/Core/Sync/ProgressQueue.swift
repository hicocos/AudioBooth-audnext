import Foundation
import Observation

/// Appends and receipt commits are synchronous transactions. Every network
/// suspension is outside a transaction, so a late acknowledgement can never
/// replace events that arrived while the batch was in flight.
@MainActor @Observable
final class ProgressQueue {
  private let api: ReaderAPI
  private let files: DeviceFiles
  private(set) var branches: [ReaderID: ProgressBranch] = [:]
  private(set) var damaged = false
  private(set) var unsaved: Set<ReaderID> = []
  private(set) var problems: [ReaderID: String] = [:]
  private(set) var lastSaved: Date?
  private(set) var completions: [ReaderID: Completion] = [:]
  @ObservationIgnored var completed: (@MainActor (Completion) -> Void)?
  @ObservationIgnored var resolved: (@MainActor (PlaybackLease, Resolution) -> Void)?
  var pendingFinishes: Int { branches.values.filter { $0.completion != nil }.count }
  private var running: [ReaderID: Task<Void, Never>] = [:]
  @ObservationIgnored private var retries: [ReaderID: (task: Task<Void, Never>, serverRequested: Bool)] = [:]
  @ObservationIgnored private var failures: [ReaderID: Int] = [:]
  @ObservationIgnored private var stopped = false
  var limit: Int = 1
  var connected = true

  var pending: Int { branches.values.reduce(0) { $0 + $1.events.count } }
  var conflicts: Int { branches.values.filter { $0.conflict != nil }.count }
  var syncing: Bool { !running.isEmpty }
  var pendingBranches: [ProgressBranch] {
    branches.values.filter(\.pending).sorted { $0.updatedAt > $1.updatedAt }
  }

  init(api: ReaderAPI, files: DeviceFiles) throws {
    self.api = api
    self.files = files
    for name in try files.names(ending: ProgressBranch.suffix) {
      do {
        guard var branch: ProgressBranch = try files.load(name), branch.file == name else { throw ReaderError.storage }
        try branch.validate(device: api.identity.deviceId)
        // An interrupted online player will create a fresh session. The old
        // branch remains available for draining and conflict resolution only.
        if !branch.offline { branch.finish() }
        if branch.done { try files.remove(name) } else { branches[branch.id] = branch }
      } catch {
        damaged = true
      }
    }
  }

  private func save(_ branch: ProgressBranch) throws {
    if branch.done {
      try files.remove(branch.file)
      branches.removeValue(forKey: branch.id)
      problems.removeValue(forKey: branch.id)
    } else {
      try files.save(branch, as: branch.file)
      branches[branch.id] = branch
    }
    unsaved.remove(branch.id)
  }

  func record(
    _ action: PlaybackAction,
    at position: Position,
    listenedMs: Int64? = nil,
    lease: PlaybackLease,
    title: String,
    offline: Bool = false,
    finishWithRevision revision: Int64? = nil
  ) throws {
    guard api.identity.deviceId == lease.deviceId else { throw ReaderError.invalidSession }
    if action == .play || action == .seek {
      try cancelFinishes(item: lease.itemId)
    }
    var branch = branches[lease.branchId] ?? ProgressBranch(lease: lease, title: title, offline: offline)
    guard branch.offline == offline, branch.lease.matches(lease) else { throw ReaderError.progress }
    try branch.append(action, position: position, listenedMs: listenedMs, coalesce: !connected)
    if branch.completion?.position != position { branch.completion = nil }
    if let revision, branch.mode == .progress, !branch.archived, branch.completion == nil,
      action == .stop || action == .pause, position.bookMs > 0
    {
      branch.completion = .init(key: ReaderID(), position: position, expectedRevision: revision)
    }
    do { try save(branch) } catch {
      // Keep the complete interval in memory and retain its sequence number.
      // No network submission is allowed until a later save succeeds.
      branches[branch.id] = branch
      unsaved.insert(branch.id)
      problems[branch.id] = ReaderError.message(error)
      throw error
    }
  }

  func retainForOffline(_ lease: PlaybackLease) throws {
    guard var branch = branches[lease.branchId] else { return }
    guard branch.lease.matches(lease) else { throw ReaderError.progress }
    try branch.retainForOffline()
    try save(branch)
  }

  func retireOffline(_ lease: PlaybackLease?) throws {
    guard let lease, var branch = branches[lease.branchId], branch.offline else { return }
    branch.finish()
    try save(branch)
    schedule(branch.id)
  }

  func schedule(_ id: ReaderID, immediate: Bool = false) {
    // A manual retry or a recovered network can bypass local exponential
    // backoff. A rate limit from the server must still run to completion.
    if immediate, connected, retries[id]?.serverRequested == false {
      retries.removeValue(forKey: id)?.task.cancel()
    }
    if unsaved.contains(id), let branch = branches[id] {
      do { try save(branch) } catch { return }
    }
    guard !stopped, connected, running[id] == nil, retries[id] == nil, let branch = branches[id], !branch.archived,
      branch.pending
    else { return }
    running[id] = Task { [weak self] in
      guard let self else { return }
      defer { running.removeValue(forKey: id) }
      do {
        try await drain(id)
        problems[id] = nil
        failures[id] = nil
      } catch is CancellationError {
        // The next attempt probes the saved batch ID.
      } catch {
        problems[id] = ReaderError.message(error)
        if let error = error as? ReaderError { backOff(id, error: error) }
      }
    }
  }

  private func backOff(_ id: ReaderID, error: ReaderError) {
    guard !stopped, connected, error.canRetry || error.retryDelay != nil else { return }
    let attempt = min(6, failures[id, default: 0])
    failures[id] = attempt + 1
    let delay = error.retryDelay ?? min(240, 5 << attempt)
    let task = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.retries[id] = nil
      self?.schedule(id)
    }
    retries[id] = (task, error.retryDelay != nil)
  }

  func flush(_ id: ReaderID, immediate: Bool = false) async {
    schedule(id, immediate: immediate)
    await running[id]?.value
  }

  func retryAll(immediate: Bool = false) {
    for id in branches.keys { schedule(id, immediate: immediate) }
  }

  func cancel() {
    stopped = true
    for task in running.values { task.cancel() }
    for retry in retries.values { retry.task.cancel() }
    retries.removeAll()
  }

  func apply(_ resolution: Resolution, branch id: ReaderID) throws {
    guard var branch = branches[id], branch.conflict == resolution.conflictId else { return }
    try branch.resolve(resolution)
    try save(branch)
    resolved?(branch.lease, resolution)
    schedule(id)
  }

  private func drain(_ id: ReaderID) async throws {
    var maximum = limit
    while connected, var branch = branches[id], !branch.archived {
      try Task.checkCancellation()
      if unsaved.contains(id) { try save(branch) }
      if let conflict = branch.conflict {
        let result = try await api.conflict(conflict)
        guard result.branchId == id else { throw ReaderError.progress }
        guard result.state == .resolved, let resolution = result.resolution else { return }
        try apply(resolution, branch: id)
        continue
      }
      if branch.events.isEmpty {
        if let intent = branch.completion { try await submitCompletion(intent, branch: branch) }
        if branches[id]?.events.isEmpty == false { continue }
        break
      }
      let recovering = branch.body != nil
      do {
        let (batch, body) = try branch.prepare(limit: maximum)
        if !recovering { try save(branch) }
        let receipt: Receipt
        do {
          receipt = try await api.submit(batch, body: body, lease: branch.lease, recovering: recovering)
        } catch let failure as ReaderError {
          switch failure {
          case .server(413, _, _), .server(429, _, "sync_batch"):
            guard var latest = branches[id], latest.body == body, batch.events.count > 1 else { throw failure }
            maximum = max(1, batch.events.count / 2)
            latest.splitRejectedBatch()
            try save(latest)
            continue
          default: throw failure
          }
        }
        try Task.checkCancellation()
        guard var latest = branches[id] else { return }
        try latest.accept(receipt, submitted: batch, bytes: body)
        try save(latest)
        lastSaved = Date()
        if latest.conflict != nil { break }
      } catch ReaderError.server(410, let code, _) {
        if var latest = branches[id] {
          latest.archive()
          try save(latest)
        }
        throw ReaderError.server(410, code)
      }
    }
  }
}

extension ProgressQueue {
  func observeCompletion(_ value: Completion) {
    if let known = completions[value.itemId], known.revision >= value.revision { return }
    completions[value.itemId] = value
  }

  func cancelFinishes(item: ReaderID? = nil) throws {
    for var branch in branches.values where branch.completion != nil && (item == nil || item == branch.lease.itemId) {
      branch.completion = nil
      try save(branch)
    }
  }

  func toggleCompletion(_ value: Completion) async throws -> Completion {
    try cancelFinishes(item: value.itemId)
    let result = try await api.toggleCompletion(value)
    observeCompletion(result)
    completed?(result)
    return result
  }

  /// A finish is conditional on the exact committed end of this edition.
  /// Keep one idempotency key across retry, suspension and cold launch.
  private func submitCompletion(_ intent: ProgressBranch.Finish, branch: ProgressBranch) async throws {
    let item = branch.lease.itemId
    let id = branch.id
    func current() -> Bool {
      guard connected && !stopped && !Task.isCancelled,
        let live = branches[id], live.completion == intent,
        live.events.isEmpty, live.conflict == nil, live.mode == .progress, !live.archived,
        live.last == intent.position, live.base == branch.base
      else { return false }
      return true
    }
    func clear() throws {
      guard var live = branches[id], live.completion == intent else { return }
      live.completion = nil
      try save(live)
    }
    guard current() else { return }
    do {
      let state = try await api.completion(item)
      guard current() else { return }
      observeCompletion(state)
      guard !state.completed, state.revision == intent.expectedRevision else {
        try clear()
        if state.completed { completed?(state) }
        return
      }
      let remote = try await api.progress(item)
      guard current() else { return }
      guard remote.position == intent.position, remote.revision == branch.base else {
        try clear()
        return
      }
      let receipt = try await api.toggleCompletion(state, key: intent.key)
      guard current() else { return }
      try clear()
      observeCompletion(receipt)
      completed?(receipt)
    } catch let failure as ReaderError where failure.code == "REVISION_MISMATCH" || failure.invalidatesEntry {
      try clear()
    }
  }
}
