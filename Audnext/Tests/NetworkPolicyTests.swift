import Foundation
import Testing

@testable import AudnextCore

@Test func loginCodeIsOptionalAndPasteFriendly() throws {
  func form(_ raw: String?) throws -> LoginForm {
    try LoginForm(username: "读者", password: "fixture", device: nil, code: raw, proof: nil)
  }
  #expect(try form(nil).telegram == nil)
  #expect(try form("aB23- cd45   ef67\n").telegram?.code == "AB23CD45EF67")
  for code in ["", "AB23CD45EF678", "AB23CD45EF6", "0B23CD45EF67", "AB23OI45EF67", "ßB23CD45EF67"] {
    #expect(throws: ReaderError.self) { try form(code) }
  }
}

@Test func privateAddressConsentAndCookies() async throws {
  for input in [
    "http://10.0.0.1", "http://172.16.0.1:8080", "http://172.31.255.254", "http://192.168.0.22",
    "http://[fd01::11]:8800", "http://[fc00::1]",
  ] {
    let origin = try Origin(input)
    #expect(origin.value == input)
    #expect(try origin.url(path: "/api/v1/site").absoluteString == input + "/api/v1/site")
  }
  for denied in [
    "http://127.0.0.1", "http://8.8.8.8", "http://172.32.1.1", "http://169.254.1.1", "http://192.168.01.1",
    "http://example.org", "http://10.1", "http://10.0.0.1@host", "http://[fe80::1]", "http://[::1]",
    "http://[::ffff:10.0.0.1]", "http://0x0a000001", "http://167772161", "http://10.1.2.3:0",
    "http://192.168.1.1/?x", "http://10.1.2.3//", "http://10.0.0.1/abs",
  ] {
    #expect(throws: ReaderError.self) { try Origin(denied) }
  }
  let origin = try Origin("http://192.168.1.20:8080/")
  let other = try Origin("http://192.168.1.20:8090")
  let tls = try Origin("192.168.1.20:8080")
  #expect(!tls.isLocalHTTP)
  let approval = LocalApproval()
  let first = ReaderID()
  approval.changed(to: first)
  let auth = Fixture.auth()
  let cookie = try #require(auth.cookies).replacingOccurrences(of: "__Secure-", with: "")
    .replacingOccurrences(of: "; Secure", with: "")
  let response = Response(200, data: auth.data, cookies: cookie)
  #expect(throws: ReaderError.invalidSession) { try Credentials(auth, origin: origin) }
  #expect(throws: ReaderError.invalidSession) { try Credentials(response, origin: tls) }
  let transport = Stub { request, _ in
    #expect(!request.allowsCellularAccess)
    #expect(request.value(forHTTPHeaderField: "Origin") == origin.value)
    return response
  }
  let site = Site(origin: origin, store: MemoryStore(), transport: transport, approval: approval)
  await #expect(throws: ReaderError.localPaused) { try await site.login(username: "u", password: "p") }
  #expect(await transport.all().isEmpty)
  try approval.approve(origin, on: first)
  #expect(approval.current(for: other) == nil)
  let client = try await site.login(username: "u", password: "p")
  let granted = try #require(approval.current(for: origin))
  approval.changed(to: ReaderID())
  #expect(!granted.valid)
  #expect(throws: ReaderError.localPaused) { try approval.approve(origin, on: first) }
  await #expect(throws: ReaderError.localPaused) { try await client.data(Request(.get, "me")) }
  #expect(await transport.all().count == 1)
}

@Test func profileMigrationSwitchAndRemoval() throws {
  let store = MemoryStore()
  let vault = AccountVault(store: store)
  let a = try Credentials(Fixture.auth(), origin: Fixture.origin).saved
  let b = try Credentials(Fixture.auth(refresh: "z"), origin: Origin("other.example.org")).saved
  try store.write(Wire.encode(a), for: RememberedLogin.storageKey)
  #expect(try vault.current()?.id == a.id)
  try vault.update(a.id, username: "甲", label: "书房")
  try vault.leave(a.id, retainLogin: true)
  try vault.signedIn(b, username: "乙", keep: true)
  #expect(try vault.current()?.id == b.id)
  #expect(throws: ReaderError.loginRequired) { try vault.consume(a) }
  #expect(try vault.select(a.id))
  try vault.consume(a)
  #expect(try vault.current() == nil)
  try vault.rotated(a)
  try vault.leave(b.id, removeProfile: true)
  #expect(try vault.current()?.id == a.id)
  #expect(try vault.profiles().map(\.username) == ["甲"])
  try vault.leave(a.id)
  #expect(try !vault.select(a.id))
  #expect(try vault.profiles().first?.hasSession == false)
}

@Test func scannedOriginsAreHttpsOnlyAndNeverContainSecrets() throws {
  #expect(try Origin.scanned(" HTTPS://Library.example.org:443/ ").value == "https://library.example.org")
  for candidate in [
    "http://192.168.0.7:81", "library.example.org", "https://user:pass@example.org",
    "https://example.org/app", "https://example.org?token=example", "https://example.org#section",
    "https://example.org\nhttps://other.example.org",
  ] {
    #expect(throws: ReaderError.self) { try Origin.scanned(candidate) }
  }
}

@Test @MainActor func connectionCheckUsesReadOnlyRoutesAndNoMediaSlots() async throws {
  let book = Edition()
  let stub = Stub { request, _ in
    #expect(request.httpMethod == "GET" && request.httpBody == nil)
    let path = request.url?.path ?? ""
    if path.hasSuffix("/site") {
      #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
      return Response(
        200,
        data: Data(#"{"name":"家庭书房","setup_required":false,"maintenance":false,"web_playback":true}"#.utf8)
      )
    }
    if path.hasSuffix("/me") {
      return Response(
        200,
        data: Data(#"{"username":"test","limits":{"device_limit":4,"playback_limit":2,"sync_batch":20}}"#.utf8)
      )
    }
    if path.hasSuffix("/items") {
      #expect(request.url?.query?.contains("limit=1") == true)
      return Response(200, data: Data(#"{"items":[]}"#.utf8))
    }
    guard path.hasSuffix("/items/\(book.item)") else { throw ReaderError.invalidResponse }
    return Response(200, data: book.detail)
  }
  let server = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let api = try Fixture.client(stub)
  for check in ConnectionCheck.allCases {
    let value = await check.run(on: server, api: api, item: book.item, library: nil)
    #expect(value.state == .ok)
  }
  let empty = await ConnectionCheck.playback.run(on: server, api: api, item: nil, library: nil)
  #expect(empty.state == .notice)
  let other = Site(origin: try Origin("https://another.example.org"), store: MemoryStore(), transport: stub)
  let invalid = await ConnectionCheck.site.run(on: other, api: api, item: nil, library: nil)
  #expect(invalid.state == .issue)
  #expect(await stub.all().count == 4)
}

@Test func slowChecksCanBeCancelledWithoutBlockingOtherResults() async throws {
  let stub = Stub { _, _ in
    try await Task.sleep(for: .seconds(90)); return Response(500)
  }
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let api = try Fixture.client(stub)
  let slow = await ConnectionCheck.site.run(on: site, api: api, item: nil, library: nil, timeout: .milliseconds(10))
  #expect(slow.state == .issue && slow.detail.contains("超时"))
}
