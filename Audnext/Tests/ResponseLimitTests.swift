import Foundation
import Testing

@testable import AudnextCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private func limitedRequest(_ span: String = "bytes=0-19") throws -> URLRequest {
  let url = try Fixture.origin.url(path: "/api/v1/media/test", query: [:])
  var request = URLRequest(url: url)
  request.setValue(span, forHTTPHeaderField: "Range")
  request.setValue("\"sample\"", forHTTPHeaderField: "If-Range")
  return request
}

private func response(
  _ request: URLRequest,
  status: Int = 206,
  range: String? = "bytes 0-19/14000",
  length: Int? = nil,
  tag: String? = "\"sample\""
) throws -> HTTPURLResponse {
  var fields: [String: String] = [:]
  fields["Content-Length"] = length.map(String.init)
  fields["Content-Range"] = range
  fields["ETag"] = tag
  let url = try #require(request.url)
  return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields))
}

@Test func boundedMediaRejectsOversizedHeadersAndChunkedBodiesBeforeAppending() throws {
  let request = try limitedRequest()
  let ignored = try response(request, status: 200, range: nil, length: 30_000_000)
  #expect(throws: ReaderError.mediaChanged) { try ResponseBuffer(request: request, response: ignored) }
  let weak = try response(request, tag: "W/\"sample\"")
  #expect(throws: ReaderError.mediaChanged) { try ResponseBuffer(request: request, response: weak) }
  let offset = try limitedRequest("bytes=20-39")
  let entire = try response(offset, status: 200, range: nil, length: 20)
  #expect(throws: ReaderError.mediaChanged) { try ResponseBuffer(request: offset, response: entire) }
  let wrong = try response(request, range: "bytes 1-19/14000")
  #expect(throws: ReaderError.mediaChanged) { try ResponseBuffer(request: request, response: wrong) }
  var buffer = try ResponseBuffer(request: request, response: response(request))
  try buffer.append(Data(repeating: 1, count: 18))
  #expect(throws: ReaderError.mediaChanged) { try buffer.append(Data(repeating: 2, count: 3)) }
  #expect(buffer.data.count == 18)
  try buffer.append(Data([2, 3]))
  #expect(buffer.data.count == 20)
  let small = try response(request, status: 200, range: nil, length: 20)
  #expect(try ResponseBuffer(request: request, response: small).maximum == 20)
  // A login expiry must not be mistaken for a replaced audio file.
  var denial = try ResponseBuffer(request: request, response: response(request, status: 401, range: nil, tag: nil))
  try denial.append(Data(repeating: 42, count: 256))
  #expect(denial.response.statusCode == 401)
}

@Test func limitsAreSpecificToGitHubExportsAndOrdinaryResources() throws {
  for (url, ceiling) in [
    ("https://api.github.com/repos/test/test/releases/latest", 2 * 1024 * 1024),
    ("https://example.org/api/v1/me/export/bookmarks", RecordVolume.maximum),
    ("https://example.org/api/v1/book", 32 * 1024 * 1024),
  ] {
    let request = URLRequest(url: try #require(URL(string: url)))
    let oversized = try response(request, status: 200, range: nil, length: ceiling + 1)
    let accepted = try response(request, status: 200, range: nil, length: ceiling)
    #expect(throws: ReaderError.invalidResponse) { try ResponseBuffer(request: request, response: oversized) }
    #expect(try ResponseBuffer(request: request, response: accepted).maximum == ceiling)
  }
}

/// Isolate transport lifecycle tests from external networks and DNS.
private final class FixtureProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url, url.lastPathComponent != "paused",
      let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
    else { return }
    client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(url.lastPathComponent.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@Test func sessionSeparatesConcurrentRepliesAndFinishesCancelledTasks() async throws {
  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [FixtureProtocol.self]
  config.timeoutIntervalForResource = 4
  let session = SiteSession(configuration: config)
  let base = try Fixture.origin.url(path: "/api/v1/media/test", query: [:])
  let paused = URLRequest(url: base.appendingPathComponent("paused"))
  let first = Task { try await session.receive(paused) }
  try await withThrowingTaskGroup(of: Void.self) { group in
    for index in 1...20 {
      group.addTask {
        let request = URLRequest(url: base.appendingPathComponent("\(index)"))
        let (bytes, result) = try await session.receive(request)
        #expect(String(decoding: bytes, as: UTF8.self) == String(index) && result.url == request.url)
      }
    }
    try await group.waitForAll()
  }
  first.cancel()
  await #expect(throws: CancellationError.self) { try await first.value }
  let second = Task { try await session.receive(paused) }
  try await Task.sleep(for: .milliseconds(10))
  session.invalidateAndCancel()
  await #expect(throws: (any Error).self) { try await second.value }
  await #expect(throws: CancellationError.self) { try await session.receive(paused) }
}
