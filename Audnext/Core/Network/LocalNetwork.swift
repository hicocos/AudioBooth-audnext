import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

extension Origin {
  var isLocalHTTP: Bool { value.hasPrefix("http://") }
  var cookiePrefix: String { isLocalHTTP ? "" : "__Secure-" }
  var accessCookieName: String { cookiePrefix + "audiobook-access" }
  var refreshCookieName: String { cookiePrefix + "audiobook-refresh" }

  /// Parse the literal authority before URL normalization can translate an
  /// octal component, integer form or encoded hostname into a private address.
  static func privateAddress(_ text: String) throws -> String {
    let input = text.hasSuffix("/") ? String(text.dropLast()) : text
    let authority = input.dropFirst(7)
    guard text.hasPrefix("http://"), !authority.isEmpty, authority.allSatisfy(\.isASCII) else {
      throw ReaderError.invalidLocalAddress
    }
    let host: String
    let tail: Substring
    if authority.first == "[", let close = authority.firstIndex(of: "]") {
      let literal = String(authority[authority.index(after: authority.startIndex)..<close])
      guard !literal.contains("."), !literal.contains("%") else { throw ReaderError.invalidLocalAddress }
      var address = in6_addr()
      guard inet_pton(AF_INET6, literal, &address) == 1,
        withUnsafeBytes(of: address, { $0[0] & 0xfe == 0xfc })
      else { throw ReaderError.invalidLocalAddress }
      var bytes = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
      guard inet_ntop(AF_INET6, &address, &bytes, socklen_t(bytes.count)) != nil else {
        throw ReaderError.invalidLocalAddress
      }
      host = "[" + String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + "]"
      tail = authority[authority.index(after: close)...]
    } else {
      let literal = authority.prefix { $0 != ":" }
      guard !literal.contains(where: \.isLetter) else { throw ReaderError.invalidSite }
      let pieces = literal.split(separator: ".", omittingEmptySubsequences: false)
      let parts = pieces.compactMap { part -> UInt8? in
        guard let n = UInt8(part), String(n) == part else { return nil }
        return n
      }
      guard pieces.count == 4, parts.count == 4,
        parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
      else { throw ReaderError.invalidLocalAddress }
      host = String(literal)
      tail = authority.dropFirst(literal.count)
    }
    var result = "http://" + host
    if !tail.isEmpty {
      let port = tail.dropFirst()
      guard tail.first == ":", !port.isEmpty, port.allSatisfy(\.isNumber), let number = UInt16(port), number > 0 else {
        throw ReaderError.invalidLocalAddress
      }
      if number != 80 { result += ":\(number)" }
    }
    return result
  }

  func owns(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.user == nil, components.password == nil, components.fragment == nil,
      url.absoluteString.hasPrefix(value + "/api/v1/")
    else { return false }
    return true
  }
}

/// A new URL session for each approval prevents the reuse of a connection on
/// a different network. There is no persisted Wi-Fi identity or implicit grant.
final class LocalConnection: @unchecked Sendable {
  let origin: Origin
  let session: SiteSession
  private let lock = NSLock()
  private var active = true
  var valid: Bool { lock.withLock { active } }

  fileprivate init(origin: Origin) {
    self.origin = origin
    session = SiteTransport.makeSession(localOnly: true)
  }

  fileprivate func revoke() {
    lock.withLock { active = false }
    session.invalidateAndCancel()
  }

  deinit { session.invalidateAndCancel() }
}

final class LocalApproval: @unchecked Sendable {
  private let lock = NSLock()
  private var connection: LocalConnection?
  private var network: ReaderID?

  func changed(to current: ReaderID?) {
    let old = lock.withLock { () -> LocalConnection? in
      guard network != current else { return nil }
      network = current
      defer { connection = nil }
      return connection
    }
    old?.revoke()
  }

  func approve(_ origin: Origin, on expected: ReaderID) throws {
    let old = try lock.withLock { () throws -> LocalConnection? in
      guard origin.isLocalHTTP, network == expected else { throw ReaderError.localPaused }
      defer { connection = LocalConnection(origin: origin) }
      return connection
    }
    old?.revoke()
  }

  func pause() {
    let old = lock.withLock { () -> LocalConnection? in
      defer { connection = nil }
      return connection
    }
    old?.revoke()
  }

  func current(for origin: Origin) -> LocalConnection? {
    lock.withLock { connection?.origin == origin ? connection : nil }
  }
}
