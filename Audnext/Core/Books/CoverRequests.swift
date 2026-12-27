import Foundation

/// Visible thumbnails, prefetch and system artwork can all need the same
/// resource. Cancel the underlying work only after the last consumer leaves.
@MainActor
final class CoverRequests<Value: Sendable> {
  enum Priority: Int { case prefetch, visible, player }

  typealias Load = @MainActor (Int) async throws -> Value
  private typealias Reply = CheckedContinuation<Value, Error>

  @MainActor private final class Job {
    let id = ReaderID()
    let cover: Cover
    var size: Int
    var priority: Priority
    var clients: [ReaderID: Reply] = [:]
    let load: Load
    var task: Task<Void, Never>?

    init(cover: Cover, size: Int, priority: Priority, load: @escaping Load) {
      self.cover = cover
      self.size = size
      self.priority = priority
      self.load = load
    }
  }

  private let capacity: Int
  private var jobs: [Job] = []
  private var scheduled = false

  var subscribers: Int { jobs.reduce(0) { $0 + $1.clients.count } }

  init(capacity: Int = 3) { self.capacity = max(1, capacity) }

  func value(for cover: Cover, size: Int, priority: Priority, load: @escaping Load) async throws -> Value {
    let client = ReaderID()
    let result = try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { (reply: Reply) in
        // A queued thumbnail can be promoted before the first network
        // read. Never stretch an already running smaller request.
        if let job = jobs.first(where: { $0.cover == cover && ($0.size >= size || $0.task == nil) }) {
          job.clients[client] = reply
          job.size = max(size, job.size)
          if priority.rawValue > job.priority.rawValue { job.priority = priority }
        } else {
          let job = Job(cover: cover, size: size, priority: priority, load: load)
          job.clients[client] = reply
          jobs.append(job)
        }
        schedule()
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancel(client) }
    }
    try Task.checkCancellation()
    return result
  }

  func cancelAll() {
    let previous = jobs
    jobs.removeAll()
    for job in previous {
      job.task?.cancel()
      for reply in job.clients.values { reply.resume(throwing: CancellationError()) }
    }
  }

  private func cancel(_ client: ReaderID) {
    guard let i = jobs.firstIndex(where: { $0.clients[client] != nil }) else { return }
    let job = jobs[i]
    job.clients.removeValue(forKey: client)?.resume(throwing: CancellationError())
    if job.clients.isEmpty {
      jobs.remove(at: i)
      job.task?.cancel()
      schedule()
    }
  }

  private func schedule() {
    guard !scheduled, !jobs.isEmpty else { return }
    scheduled = true
    Task { [weak self] in self?.startWaiting() }
  }

  private func startWaiting() {
    scheduled = false
    var available = capacity - jobs.lazy.filter { $0.task != nil }.count
    while available > 0 {
      // Within each priority run in request order, with the playing
      // album ahead of the scrolling list and speculative thumbnails.
      guard
        let job = jobs.lazy.filter({ $0.task == nil }).max(by: {
          $0.priority.rawValue < $1.priority.rawValue
        })
      else { return }
      available -= 1
      let id = job.id
      let size = job.size
      let load = job.load
      job.task = Task(priority: job.priority == .prefetch ? .utility : .userInitiated) { [weak self] in
        do {
          try Task.checkCancellation()
          let value = try await load(size)
          self?.finish(id, result: .success(value))
        } catch {
          self?.finish(id, result: .failure(error))
        }
      }
    }
  }

  private func finish(_ id: ReaderID, result: Result<Value, Error>) {
    guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
    let job = jobs.remove(at: i)
    for reply in job.clients.values { reply.resume(with: result) }
    schedule()
  }
}
