import Foundation
import Testing

@testable import AudnextCore

@Test func validateOriginCookiesAndQuery() throws {
  let origin = try Origin(" BOOKS.example.org:443/ ")
  #expect(origin.value == "https://books.example.org")
  for value in ["http://example.org", "https://a/b", "https://a@host", "host?user=1", "https://x#frag", "a:98765"] {
    #expect(throws: ReaderError.invalidSite) { try Origin(value) }
  }
  let url = try origin.url(path: "/api/v1/items", query: ["q": "雨+夜 & 书"])
  #expect(url.absoluteString.contains("%2B"))
  #expect(url.absoluteString.contains("%26"))
  #expect(throws: ReaderError.invalidResponse) { try origin.url(path: "/api/v1/../other") }
  let auth = Fixture.auth()
  let cookies = try #require(auth.cookies)
  for invalid in [
    cookies + ", " + cookies,
    cookies.replacingOccurrences(of: "Secure;", with: "Domain=example.org;"),
    cookies.replacingOccurrences(of: "Path=/api/v1;", with: "Path=/;"),
    cookies.replacingOccurrences(of: "Max-Age=300", with: "Max-Age=0"),
    cookies.replacingOccurrences(of: "HttpOnly;", with: ""),
  ] {
    #expect(throws: ReaderError.invalidSession) {
      try Credentials(Response(200, data: auth.data, cookies: invalid), origin: origin)
    }
  }
}

@Test func oneRefreshAcrossPagesAndReuseDevice() async throws {
  let store = MemoryStore()
  let stub = Stub { request, count in
    let cookie = request.value(forHTTPHeaderField: "Cookie")
    let origin = request.value(forHTTPHeaderField: "Origin")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(!request.httpShouldHandleCookies)
    if request.httpMethod != "GET" { #expect(origin == Fixture.origin.value) }
    switch request.url?.path {
    case "/api/v1/auth/login":
      #expect(cookie == nil)
      let json = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
      #expect(json["device_id"] == (count == 1 ? nil : Fixture.device.description))
      #expect(json["transport"] == "web")
      return Fixture.auth()
    case "/api/v1/auth/refresh":
      #expect(cookie == Credentials.refreshName + "=" + String(repeating: "r", count: 43))
      #expect(request.httpBody == nil)
      try await Task.sleep(for: .milliseconds(15))
      return Fixture.auth(access: "b", refresh: "s")
    case "/api/v1/auth/logout":
      #expect(cookie?.hasPrefix(Credentials.accessName + "=") == true)
      return Response(204)
    case "/api/v1/me":
      #expect(origin == nil)
      #expect(cookie?.contains("refresh") == false)
      if cookie?.hasSuffix("a") == true { return Response(401) }
      return Response(200, data: Data("true".utf8))
    default: throw ReaderError.invalidResponse
    }
  }
  let site = Site(origin: Fixture.origin, store: store, transport: stub)
  let client = try await site.login(username: "读者", password: "test")
  try await withThrowingTaskGroup(of: Void.self) { group in
    for _ in 0..<12 {
      group.addTask {
        let ok: Bool = try await client.get("me")
        #expect(ok)
      }
    }
    try await group.waitForAll()
  }
  #expect(await stub.count("/api/v1/auth/refresh") == 1)
  #expect(try RememberedLogin.read(from: store)?.refresh == String(repeating: "s", count: 43))
  try await client.logout()
  #expect(try RememberedLogin.read(from: store) == nil)
  _ = try await site.login(username: "读者", password: "test")
}

@Test func siteTimestampsRetainTheDateAndOptionalFraction() throws {
  struct Expiry: Decodable { let expires: Date }
  let whole = try Wire.decode(Expiry.self, from: Data(#"{"expires":"2027-01-02T03:04:05Z"}"#.utf8))
  let precise = try Wire.decode(Expiry.self, from: Data(#"{"expires":"2027-01-02T03:04:05.123456Z"}"#.utf8))
  #expect(abs(precise.expires.timeIntervalSince(whole.expires) - 0.123456) < 0.001)
  #expect(throws: ReaderError.invalidResponse) {
    try Wire.decode(Expiry.self, from: Data(#"{"expires":"03:04:05.123"}"#.utf8))
  }
}

@Test func passwordUpdatesRejectMismatchesAndOnlyClearLoginOnAcceptance() async throws {
  let store = MemoryStore()
  let original = ReaderID().description
  let new = ReaderID().description
  let change = try PasswordChange(current: original, new: new, confirmation: new)
  for invalid in ["123", new + "\r", new + "\0", original] {
    #expect(throws: ReaderError.self) { try PasswordChange(current: original, new: invalid, confirmation: invalid) }
  }
  #expect(throws: ReaderError.self) { try PasswordChange(current: original, new: new, confirmation: new + " ") }
  let stub = Stub { request, count in
    switch request.url?.path {
    case "/api/v1/auth/login": return Fixture.auth()
    case "/api/v1/me/password":
      #expect(request.httpMethod == "POST" && request.url?.query == nil)
      #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
      let payload = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: String]
      #expect(Set(payload?.keys.map { $0 } ?? []) == ["current_password", "new_password"])
      if count == 1 { return Response(422, data: Data(#"{"code":"CURRENT_PASSWORD_INCORRECT"}"#.utf8)) }
      return Response(204)
    default: throw ReaderError.invalidResponse
    }
  }
  let site = Site(origin: Fixture.origin, store: store, transport: stub)
  let api = try await site.login(username: "测试", password: original)
  await #expect(throws: ReaderError.server(422, "CURRENT_PASSWORD_INCORRECT")) { try await api.changePassword(change) }
  #expect(try RememberedLogin.read(from: store) != nil)
  try await api.changePassword(change)
  #expect(try RememberedLogin.read(from: store) == nil)
  var reasons = [ReaderAPI.SignOutReason]()
  for await reason in api.expiration { reasons.append(reason) }
  #expect(reasons == [.passwordChanged])
  await #expect(throws: ReaderError.loginRequired) { try await api.account() }
  #expect(await stub.all().count == 3)
}

@Test func securityHistoryRejectsStalePaginationAndUsesExactScope() async throws {
  let stub = Stub { request, count in
    if request.httpMethod == "POST" {
      #expect(request.url?.path == "/api/v1/me/logout-others" && request.httpBody == nil)
      return Response(204)
    }
    #expect(request.url?.path == "/api/v1/me/security-events")
    let rows = (51...100).reversed().map { id in
      #"{"event_id":\#(id),"action":"signed_in","occurred_at":"2026-02-03T04:05:06Z"}"#
    }
    if count == 2 { #expect(request.url?.query == "before=51") }
    return Response(200, data: Data(("[" + rows.joined(separator: ",") + "]").utf8))
  }
  let api = try Fixture.client(stub)
  let first = try await api.securityEvents(before: nil)
  #expect(first.items.first?.label == "登录成功" && first.nextCursor == "51")
  await #expect(throws: ReaderError.invalidResponse) { try await api.securityEvents(before: first.nextCursor) }
  await #expect(throws: ReaderError.invalidResponse) { try await api.securityEvents(before: "-10") }
  try await api.logoutOtherDevices()
  #expect(await stub.all().count == 3)
}
