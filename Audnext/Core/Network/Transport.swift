import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Method: String, Sendable {
  case get = "GET"
  case post = "POST"
  case put = "PUT"
  case patch = "PATCH"
  case delete = "DELETE"
}

struct Request: Sendable {
  let method: Method
  let path: String
  let query: [String: String]
  let body: Data?
  let key: ReaderID?
  let status: Int
  let range: ByteRange?
  let avatar: AvatarUpload?

  init(
    _ method: Method,
    _ path: String,
    query: [String: String] = [:],
    body: Data? = nil,
    key: ReaderID? = nil,
    status: Int = 200,
    range: ByteRange? = nil,
    avatar: AvatarUpload? = nil
  ) {
    self.method = method
    self.path = "/api/v1/" + path
    self.query = query
    self.body = body
    self.key = key
    self.status = status
    self.range = range
    self.avatar = avatar
  }

  func make(origin: Origin, cookie: String?) throws -> URLRequest {
    let url = try origin.url(path: path, query: query)
    var request = URLRequest(url: url)
    request.httpMethod = method.rawValue
    request.httpShouldHandleCookies = false
    if origin.isLocalHTTP { request.allowsCellularAccess = false }
    if path.hasSuffix("/close") || path.hasSuffix("/logout") || path.hasSuffix("/presence") {
      request.timeoutInterval = 6
    } else if method == .get && path.hasSuffix("/skip-settings") {
      // Optional playback rules should not hold the audio slot for a full
      // network timeout on a slow or partially upgraded site.
      request.timeoutInterval = 5
    } else {
      request.timeoutInterval = 25
    }
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    if method != .get {
      request.setValue(origin.value, forHTTPHeaderField: "Origin")
    }
    if let avatar {
      guard method == .put && path == "/api/v1/me/avatar", cookie != nil,
        body == nil && range == nil && key == nil
      else { throw ReaderError.invalidResponse }
      request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
      request.setValue(avatar.permit, forHTTPHeaderField: "X-Avatar-Upload")
      request.httpBody = avatar.jpeg
    } else if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = body
    }
    if let key { request.setValue(key.description, forHTTPHeaderField: "Idempotency-Key") }
    if let range {
      request.allowsCellularAccess = !range.wifiOnly && !origin.isLocalHTTP
      request.setValue("bytes=\(range.start)-\(range.end)", forHTTPHeaderField: "Range")
      request.setValue(range.etag, forHTTPHeaderField: "If-Range")
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    }
    if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
    return request
  }
}

struct Response: Sendable {
  let status: Int
  let data: Data
  let cookies: String?
  let etag: String?
  let contentRange: String?
  let retryAfter: Int?
  let mimeType: String?

  init(
    _ status: Int,
    data: Data = Data(),
    cookies: String? = nil,
    etag: String? = nil,
    contentRange: String? = nil,
    retryAfter: Int? = nil,
    mimeType: String? = nil
  ) {
    self.status = status
    self.data = data
    self.cookies = cookies
    self.etag = etag
    self.contentRange = contentRange
    self.retryAfter = retryAfter
    self.mimeType = mimeType
  }

  func check(_ expected: Int) throws -> Data {
    struct Failure: Decodable {
      struct Details: Decodable { let reason: String?; let retryAfterSeconds: Int? }
      let code: String
      let details: Details?
    }
    guard status == expected else {
      guard !(200...399).contains(status) else { throw ReaderError.invalidResponse }
      let failure = try? Wire.decode(Failure.self, from: data)
      let reason = failure?.details?.reason
      if status == 503 || (status == 429 && (reason == nil || reason == "feedback")),
        let delay = [retryAfter, failure?.details?.retryAfterSeconds].compactMap({ $0 })
          .first(where: { (1...86_400).contains($0) })
      {
        throw ReaderError.retryLater(
          code: failure?.code ?? "",
          seconds: delay,
          reason: status == 429 ? reason : nil
        )
      }
      throw ReaderError.server(status, failure?.code ?? "", reason: failure?.details?.reason)
    }
    return data
  }
}

protocol Transport: Sendable {
  func send(_ request: URLRequest) async throws -> Response
}

final class SiteTransport: Transport {
  private let secureSession: SiteSession
  private let origin: Origin?
  private let approval: LocalApproval?

  init(origin: Origin? = nil, approval: LocalApproval? = nil) {
    self.origin = origin
    self.approval = approval
    secureSession = Self.makeSession(localOnly: false)
  }

  static func makeSession(localOnly: Bool) -> SiteSession {
    let config = URLSessionConfiguration.ephemeral
    if localOnly {
      config.allowsCellularAccess = false
      config.connectionProxyDictionary = [:]
    }
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForResource = 45
    return SiteSession(configuration: config)
  }

  deinit { secureSession.invalidateAndCancel() }

  func send(_ request: URLRequest) async throws -> Response {
    guard let url = request.url, origin?.owns(url) != false else { throw ReaderError.invalidSite }
    let local: LocalConnection?
    if url.scheme == "https" {
      local = nil
    } else {
      guard let origin, origin.isLocalHTTP, let approved = approval?.current(for: origin), approved.valid,
        !request.allowsCellularAccess
      else { throw ReaderError.localPaused }
      local = approved
    }
    let session = local?.session ?? secureSession
    let (data, http): (Data, HTTPURLResponse)
    do {
      (data, http) = try await session.receive(request)
      try Task.checkCancellation()
    } catch let failure as URLError
      where [
        .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRequired,
        .clientCertificateRejected,
      ].contains(failure.code)
    {
      throw ReaderError.explanation("站点证书未通过验证，请核对域名和 HTTPS 证书。")
    } catch let failure as ReaderError {
      throw failure
    } catch {
      try Task.checkCancellation()
      if local?.valid == false { throw ReaderError.localPaused }
      throw ReaderError.network
    }
    guard local?.valid != false else { throw ReaderError.localPaused }
    return Response(
      http.statusCode,
      data: data,
      cookies: http.value(forHTTPHeaderField: "Set-Cookie"),
      etag: http.value(forHTTPHeaderField: "ETag"),
      contentRange: http.value(forHTTPHeaderField: "Content-Range"),
      retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init),
      mimeType: http.mimeType
    )
  }
}
