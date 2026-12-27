import Foundation

struct Origin: Equatable, Sendable, Hashable {
  let value: String

  init(_ input: String) throws {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("http://") {
      value = try Self.privateAddress(text)
      return
    }
    let address = text.contains("://") ? text : "https://" + text
    guard !text.isEmpty, !address.contains("\\"),
      !address.contains("%"), !address.contains(where: { $0.isWhitespace || $0.isNewline }),
      var parts = URLComponents(string: address),
      parts.scheme?.lowercased() == "https",
      parts.user == nil, parts.password == nil,
      parts.query == nil, parts.fragment == nil,
      parts.path.isEmpty || parts.path == "/",
      let host = parts.url?.host, !host.isEmpty,
      !host.hasSuffix("."), (1...65535).contains(parts.port ?? 443)
    else { throw ReaderError.invalidSite }
    parts.scheme = "https"
    parts.host = host.lowercased()
    parts.path = ""
    if parts.port == 443 { parts.port = nil }
    guard let url = parts.url, url.host != nil, !url.absoluteString.hasSuffix(":") else {
      throw ReaderError.invalidSite
    }
    value = url.absoluteString
  }

  func url(path: String, query: [String: String] = [:]) throws -> URL {
    guard path.hasPrefix("/api/v1/"),
      path.utf8.allSatisfy({ $0.isPathByte }),
      !path.contains("//"),
      var parts = URLComponents(string: value)
    else { throw ReaderError.invalidResponse }
    parts.path = path
    if !query.isEmpty {
      parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
      // The service parses form-style queries. A cursor or Chinese search
      // containing a literal plus must survive that decoding unchanged.
      parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
    guard let url = parts.url else { throw ReaderError.invalidResponse }
    return url
  }
}

extension UInt8 {
  var isTokenByte: Bool {
    (65...90).contains(self) || (97...122).contains(self) || (48...57).contains(self) || self == 45 || self == 95
  }
  fileprivate var isPathByte: Bool { isTokenByte || self == 47 }
}

struct ReaderIdentity: Sendable, Equatable {
  let origin: Origin
  let userId: ReaderID
  let deviceId: ReaderID

  var accountKey: String { Wire.digest(Data("\(origin.value)\n\(userId)".utf8)) }
  var deviceKey: String { Self.key(site: origin.value, userId: userId, deviceId: deviceId) }
}

extension Origin {
  /// Scans can prefill a secure origin only. Local cleartext addresses always
  /// require manual entry and a separate network-specific confirmation.
  static func scanned(_ raw: String) throws -> Self {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (9...768).contains(value.utf8.count), value.lowercased().hasPrefix("https://"),
      !value.contains(where: \.isWhitespace), let origin = try? Origin(value), !origin.isLocalHTTP
    else {
      throw ReaderError.explanation("请扫描只含 HTTPS 站点地址的二维码。")
    }
    return origin
  }
}
