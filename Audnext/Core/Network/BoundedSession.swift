import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Check the headers before accepting the body and count actual bytes too.
/// A proxy can drop Range or Content-Length, or return decompressed data.
struct ResponseBuffer: Sendable {
  let response: HTTPURLResponse
  let maximum: Int
  private let overflow: ReaderError
  private(set) var data = Data()

  init(request: URLRequest, response: HTTPURLResponse) throws {
    guard let url = request.url, response.url == url else { throw ReaderError.invalidResponse }
    self.response = response
    let length = response.expectedContentLength
    let status = response.statusCode
    if let header = request.value(forHTTPHeaderField: "Range"), (200...299).contains(status) {
      guard header.hasPrefix("bytes=") else { throw ReaderError.invalidResponse }
      let span = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
      guard span.count == 2, let first = Int64(span[0]), let last = Int64(span[1]),
        first >= 0, first <= last, last - first < Int64(ByteRange.maximum)
      else { throw ReaderError.invalidResponse }
      guard status == 206 || (status == 200 && first == 0),
        let validator = request.value(forHTTPHeaderField: "If-Range"),
        validator == response.value(forHTTPHeaderField: "ETag")
      else { throw ReaderError.mediaChanged }
      if status == 206 {
        guard let range = response.value(forHTTPHeaderField: "Content-Range"),
          range.hasPrefix("bytes \(first)-\(last)/")
        else { throw ReaderError.mediaChanged }
      }
      maximum = Int(last - first + 1)
      overflow = .mediaChanged
    } else {
      overflow = .invalidResponse
      if request.httpMethod == "GET", url.path.hasPrefix("/api/v1/me/export/") {
        maximum = RecordVolume.maximum
      } else if url.host == "api.github.com", url.path.hasSuffix("/releases/latest") {
        maximum = 2 * 1024 * 1024
      } else if url.absoluteString == PublishedUpdate.mirrorFeed {
        maximum = 64 * 1024
      } else {
        maximum = 32 * 1024 * 1024
      }
    }
    guard length <= Int64(maximum) else { throw overflow }
    if length > 0 { data.reserveCapacity(min(Int(length), ByteRange.maximum)) }
  }

  mutating func append(_ block: Data) throws {
    guard block.count <= maximum - data.count else { throw overflow }
    data.append(block)
  }
}

/// Delegate delivery avoids copying every byte through AsyncBytes and never
/// writes API responses or complete albums to a URLSession download file.
final class SiteSession: Sendable {
  private let receiver = Receiver()
  private let session: URLSession

  init(configuration: URLSessionConfiguration) {
    session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
  }

  deinit { invalidateAndCancel() }

  func invalidateAndCancel() {
    if receiver.close() { session.invalidateAndCancel() }
  }

  func receive(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let operation = Operation(request)
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        receiver.start(operation, in: session, continuation: continuation)
      }
    } onCancel: { [receiver] in
      receiver.cancel(operation)
    }
  }

  private typealias Reply = (Data, HTTPURLResponse)
  private typealias Completion = CheckedContinuation<Reply, Error>

  // All mutable operation state is protected by the same receiver lock,
  // including cancellation before task registration.
  private final class Operation: @unchecked Sendable {
    let request: URLRequest
    var cancelled = false
    var task: URLSessionDataTask?
    var completion: Completion?
    var buffer: ResponseBuffer?
    init(_ request: URLRequest) { self.request = request }
  }

  private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var active: [Int: Operation] = [:]

    func close() -> Bool {
      lock.withLock {
        if closed { return false }
        closed = true
        return true
      }
    }

    func start(_ operation: Operation, in session: URLSession, continuation: Completion) {
      let task: URLSessionDataTask? = lock.withLock {
        guard !closed, !operation.cancelled else { return nil }
        let task = session.dataTask(with: operation.request)
        operation.task = task
        operation.completion = continuation
        active[task.taskIdentifier] = operation
        return task
      }
      guard let task else {
        continuation.resume(throwing: CancellationError())
        return
      }
      task.resume()
    }

    func cancel(_ operation: Operation) {
      let task = lock.withLock {
        operation.cancelled = true
        return operation.task
      }
      if let task { finish(task, failure: CancellationError(), cancel: true) }
    }

    private func finish(_ task: URLSessionTask, failure: Error?, cancel: Bool = false) {
      let operation = lock.withLock { active.removeValue(forKey: task.taskIdentifier) }
      guard let operation, let completion = operation.completion else { return }
      if cancel { task.cancel() }
      if let failure {
        completion.resume(throwing: failure)
      } else if let buffer = operation.buffer {
        completion.resume(returning: (buffer.data, buffer.response))
      } else {
        completion.resume(throwing: ReaderError.invalidResponse)
      }
    }

    func urlSession(
      _ session: URLSession,
      dataTask: URLSessionDataTask,
      didReceive response: URLResponse,
      completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
      do {
        guard let http = response as? HTTPURLResponse else { throw ReaderError.invalidResponse }
        try lock.withLock {
          guard let operation = active[dataTask.taskIdentifier], operation.buffer == nil else {
            throw ReaderError.invalidResponse
          }
          operation.buffer = try ResponseBuffer(request: operation.request, response: http)
        }
        completionHandler(.allow)
      } catch {
        finish(dataTask, failure: error, cancel: true)
        completionHandler(.cancel)
      }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      do {
        try lock.withLock {
          guard let operation = active[dataTask.taskIdentifier] else { return }
          guard operation.buffer != nil else { throw ReaderError.invalidResponse }
          try operation.buffer?.append(data)
        }
      } catch {
        finish(dataTask, failure: error, cancel: true)
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      finish(task, failure: error)
    }

    // Never forward a manually attached cookie or login body to a redirect.
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
  }
}
