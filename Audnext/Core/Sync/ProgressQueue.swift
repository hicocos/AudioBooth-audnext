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
  private var running: [ReaderID: Task<Void, Never>] = [:]
  @ObservationIgnored private var retries: [ReaderID: Task<Void, Never>] = [:]
  @ObservationIgnored private var failures: [ReaderID: Int] = [:]
  @ObservationIgnored private var stopped = false
  var limit: Int = 1
  var connected = true

  var pending: Int { branches.values.reduce(0) { $0 + $1.events.count } }
  var conflicts: Int { branches.values.filter { $0.conflict != nil }.count }
  var syncing: Bool { !running.isEmpty }
  var pendingBranches: [ProgressBranch] {
    branches.values.filter { !$0.events.isEmpty || $0.conflict != nil }.sorted { $0.updatedAt > $1.updatedAt }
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
    offline: Bool = false
  ) throws {
    guard api.identity.deviceId == lease.deviceId else { throw ReaderError.invalidSession }
    var branch = branches[lease.branchId] ?? ProgressBranch(lease: lease, title: title, offline: offline)
    guard branch.offline == offline, branch.lease.matches(lease) else { throw ReaderError.progress }
    try branch.append(action, position: position, listenedMs: listenedMs, coalesce: !connected)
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

  func schedule(_ id: ReaderID) {
    if unsaved.contains(id), let branch = branches[id] {
      do { try save(branch) } catch { return }
    }
    guard !stopped, connected, running[id] == nil, retries[id] == nil, let branch = branches[id], !branch.archived,
      !branch.events.isEmpty || branch.conflict != nil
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
    retries[id] = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      self?.retries[id] = nil
      self?.schedule(id)
    }
  }

  func flush(_ id: ReaderID) async {
    schedule(id)
    await running[id]?.value
  }

  func retryAll() {
    for id in branches.keys { schedule(id) }
  }

  func cancel() {
    stopped = true
    for task in running.values { task.cancel() }
    for task in retries.values { task.cancel() }
    retries.removeAll()
  }

  func apply(_ resolution: Resolution, branch id: ReaderID) throws {
    guard var branch = branches[id], branch.conflict == resolution.conflictId else { return }
    try branch.resolve(resolution)
    try save(branch)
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
      guard !branch.events.isEmpty else { break }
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
