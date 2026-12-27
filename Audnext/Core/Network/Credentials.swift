import Foundation

protocol SecureStore: Sendable {
  func read(_ key: String) throws -> Data?
  func write(_ data: Data?, for key: String) throws
}

struct RememberedLogin: Sendable, Codable {
  static let storageKey = "current.session"
  let site: String
  let userId: ReaderID
  let deviceId: ReaderID
  let refresh: String
  let expiresAt: Date

}

struct Credentials: Sendable {
  static let accessName = "__Secure-audiobook-access"
  static let refreshName = "__Secure-audiobook-refresh"

  let identity: ReaderIdentity
  let access: String
  let expiresAt: Date
  let saved: RememberedLogin
  var cookie: String { "\(identity.origin.accessCookieName)=\(access)" }

  init(_ response: Response, origin: Origin, user: ReaderID? = nil, device: ReaderID? = nil) throws {
    struct Auth: Decodable {
      struct Device: Decodable { let deviceId: ReaderID }
      let device: Device
      let userId: ReaderID
      let transport: String
      let accessExpiresAt: Date
      let refreshExpiresAt: Date
    }
    let auth = try Wire.decode(Auth.self, from: response.check(200))
    guard let header = response.cookies,
      auth.transport == "web", !auth.userId.isEmpty, !auth.device.deviceId.isEmpty,
      user == nil || user == auth.userId, device == nil || device == auth.device.deviceId,
      auth.accessExpiresAt > Date(), auth.refreshExpiresAt > Date()
    else { throw ReaderError.invalidSession }

    access = try Self.secret(in: header, name: origin.accessCookieName, path: "/api/v1", secure: !origin.isLocalHTTP)
    let refresh = try Self.secret(
      in: header,
      name: origin.refreshCookieName,
      path: "/api/v1/auth/refresh",
      secure: !origin.isLocalHTTP
    )
    identity = ReaderIdentity(origin: origin, userId: auth.userId, deviceId: auth.device.deviceId)
    expiresAt = auth.accessExpiresAt
    saved = RememberedLogin(
      site: origin.value,
      userId: auth.userId,
      deviceId: auth.device.deviceId,
      refresh: refresh,
      expiresAt: auth.refreshExpiresAt
    )
  }

  static func issuedAccess(_ response: Response, origin: Origin) -> String? {
    guard response.status == 200, let header = response.cookies,
      let access = try? secret(in: header, name: origin.accessCookieName, path: "/api/v1", secure: !origin.isLocalHTTP)
    else { return nil }
    return "\(origin.accessCookieName)=\(access)"
  }

  static func valid(_ token: String) -> Bool {
    token.utf8.count == 43 && token.utf8.allSatisfy(\.isTokenByte)
  }

  // Foundation can coalesce multiple Set-Cookie fields. Split at the next
  // cookie pair, never at the comma in an unrelated Expires attribute.
  private static func secret(in header: String, name: String, path: String, secure: Bool) throws -> String {
    let fields = header.replacingOccurrences(
      of: #",\s*(?=[^,\s;=]+=)"#,
      with: "\n",
      options: .regularExpression
    ).split(separator: "\n")
    var secret: String?
    for field in fields {
      let parts = field.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
      guard let pair = parts.first, pair.hasPrefix(name + "=") else { continue }
      let value = String(pair.dropFirst(name.count + 1))
      var attributes: [String: String] = [:]
      for part in parts.dropFirst() {
        let split = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let key = split[0].trimmingCharacters(in: .whitespaces).lowercased()
        guard attributes[key] == nil else { throw ReaderError.invalidSession }
        attributes[key] = split.count == 2 ? String(split[1]) : ""
      }
      guard secret == nil, valid(value), attributes["domain"] == nil, attributes["path"] == path,
        secure ? attributes["secure"] == "" : attributes["secure"] == nil, attributes["httponly"] == "",
        let age = Int(attributes["max-age"] ?? ""), age > 0
      else { throw ReaderError.invalidSession }
      secret = value
    }
    guard let secret else { throw ReaderError.invalidSession }
    return secret
  }
}
