import Foundation
import Testing

@testable import AudnextCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class MemoryStore: SecureStore, @unchecked Sendable {
  private var values: [String: Data] = [:]
  private let lock = NSLock()

  func read(_ key: String) throws -> Data? {
    lock.withLock { values[key] }
  }

  func write(_ data: Data?, for key: String) throws {
    lock.withLock { values[key] = data }
  }
}

actor Stub: Transport {
  typealias Handler = @Sendable (URLRequest, Int) async throws -> Response
  private var requests: [URLRequest] = []
  private let handle: Handler

  init(_ handle: @escaping Handler) { self.handle = handle }

  func send(_ request: URLRequest) async throws -> Response {
    requests.append(request)
    return try await handle(request, count(request.url?.path ?? ""))
  }

  func count(_ path: String) -> Int { requests.filter { $0.url?.path == path }.count }
  func all() -> [URLRequest] { requests }
}

enum Fixture {
  static let origin = try! Origin("https://books.example.org:9443")
  static let user = ReaderID()
  static let device = ReaderID()

  static func auth(access: Character = "a", refresh: Character = "r", user: ReaderID = user) -> Response {
    let cookies =
      "__Secure-audiobook-access=\(String(repeating: access, count: 43)); Path=/api/v1; Max-Age=300; Secure; HttpOnly; SameSite=Strict, __Secure-audiobook-refresh=\(String(repeating: refresh, count: 43)); Path=/api/v1/auth/refresh; Max-Age=3600; Secure; HttpOnly; SameSite=Strict"
    let data = Data(
      """
      {"device":{"device_id":"\(device)"}, "user_id":"\(user)", "transport":"web",
      "access_expires_at":"2099-01-01T00:00:00.234Z", "refresh_expires_at":"2099-02-01T00:00:00Z"}
      """.utf8
    )
    return Response(200, data: data, cookies: cookies)
  }

  static func client(_ stub: Stub) throws -> ReaderAPI {
    let site = Site(origin: origin, store: MemoryStore(), transport: stub)
    return ReaderAPI(site: site, tokens: try Credentials(auth(), origin: origin), remember: false)
  }
}
