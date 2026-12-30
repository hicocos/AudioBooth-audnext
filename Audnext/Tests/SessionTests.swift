import Foundation
import Testing

@testable import AudnextCore

@Test func presenceFollowsPlaybackAndDoesNotQueueOffline() async throws {
  let site = Data(#"{"name":"test","setup_required":false,"maintenance":false,"web_playback":true}"#.utf8)
  #expect(try Wire.decode(SiteRules.self, from: site).presenceState == nil)
  let modern = Data(
    #"{"name":"test","setup_required":false,"maintenance":false,"web_playback":true,"presence_state":true}"#.utf8
  )
  #expect(try Wire.decode(SiteRules.self, from: modern).presenceState == true)
  let stub = Stub { request, _ in
    #expect(request.httpMethod == "PUT")
    #expect(request.httpBody == nil)
    #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
    #expect(request.value(forHTTPHeaderField: "Cookie")?.hasPrefix(Credentials.accessName + "=") == true)
    #expect(request.url?.path == "/api/v1/me/presence")
    return Response(204, data: Data())
  }
  let api = try Fixture.client(stub)
  for (visible, playing, expected) in [
    (true, false, ReaderPresence.foreground), (true, true, .playing),
    (false, true, .backgroundPlaying), (false, false, .idle),
  ] {
    let state = ReaderPresence(visible: visible, playing: playing)
    #expect(state == expected)
    #expect(state.interval == (playing ? .seconds(30) : visible ? .seconds(60) : nil))
    await api.reportPresence(state)
  }
  await api.setConnectivity(false)
  await api.reportPresence(.playing)
  let queries = await stub.all().map { $0.url?.query ?? "" }
  #expect(queries == ["foreground", "playing", "background_playing", "idle"].map { "client=ios&state=" + $0 })
}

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

@Test func telegramOnlyChangesTheChosenReminderAndPreservesServerPolicy() async throws {
  let stub = Stub { request, count in
    #expect(request.url?.path == "/api/v1/me/telegram")
    if count == 1 {
      #expect(request.httpMethod == "GET")
    } else {
      #expect(request.httpMethod == "PUT" && request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
      let body = try JSONSerialization.jsonObject(with: #require(request.httpBody))
      let fields = try #require(body as? [String: NSNumber])
      #expect(fields["revision"]?.intValue == 8)
      if count == 2 {
        #expect(Set(fields.keys) == ["revision", "subscribed", "series"])
        #expect(fields["subscribed"]?.boolValue == true && fields["series"]?.boolValue == true)
      } else if count == 3 {
        #expect(Set(fields.keys) == ["revision", "announcements"] && fields["announcements"]?.boolValue == false)
      } else {
        #expect(Set(fields.keys) == ["revision", "subscribed"] && fields["subscribed"]?.boolValue == false)
        return Response(409, data: Data(#"{"code":"TELEGRAM_CHANGED"}"#.utf8))
      }
    }
    return Response(
      200,
      data: Data(
        """
        {"revision":8,"registered_at":"2026-03-02T05:50:12Z","username":"Reader_bot",
        "subscribed":true,"schedule":{"lead_days":5,"hour":9,"end_hour":24,"days":[7,3,1,0]},
        "series":\(count > 1),"announcements":\(count < 3),"announcements_available":true,"auto_renew_limit":20}
        """.utf8
      )
    )
  }
  let api = try Fixture.client(stub)
  let profile = try await api.telegramReminders()
  #expect(profile.supportsSeries && profile.series == false)
  let next = try await api.updateTelegram(profile, change: .repeatReminder(true))
  #expect(next.series == true && next.announcements == true)
  let saved = try await api.updateTelegram(next, change: .announcement(false))
  #expect(saved.announcements == false && saved.series == true && saved.subscribed)
  await #expect(throws: ReaderError.server(409, "TELEGRAM_CHANGED")) {
    try await api.updateTelegram(saved, change: .expiry(false))
  }
  #expect(await stub.all().count == 4)
}

@Test func telegramAcceptsSingleRemindersAndRejectsInvalidOrUnavailableOptions() throws {
  func status(_ schedule: String, revision: Int64 = 1, name: String = "Voice_Reader") throws -> TelegramReminders {
    let text = """
      {"revision":\(revision),"registered_at":"2026-01-01T08:00:00Z","username":"\(name)",
      "subscribed":true,"schedule":\(schedule)}
      """
    return try Wire.decode(TelegramReminders.self, from: Data(text.utf8)).checked()
  }
  let old = try status(#"{"lead_days":5,"hour":8,"end_hour":18}"#)
  #expect(old.schedule?.hour == 8 && !old.supportsSeries)
  #expect(throws: ReaderError.self) { try old.payload(for: .repeatReminder(true)) }
  #expect(throws: ReaderError.self) { try old.payload(for: .announcement(true)) }
  let suspended = try status("null")
  let body = try JSONSerialization.jsonObject(with: suspended.payload(for: .expiry(false)))
  #expect((body as? [String: NSNumber])?["subscribed"]?.boolValue == false)
  #expect(throws: ReaderError.self) { try suspended.payload(for: .expiry(true)) }
  #expect(throws: ReaderError.invalidResponse) { try status("null", revision: 0) }
  #expect(throws: ReaderError.invalidResponse) { try status("null", name: "bot/extra") }
  for invalid in [
    #"{"lead_days":0,"hour":0,"end_hour":20}"#,
    #"{"lead_days":3,"hour":15,"end_hour":15}"#,
    #"{"lead_days":3,"hour":0,"end_hour":20,"days":[1,1]}"#,
    #"{"lead_days":3,"hour":0,"end_hour":20,"days":[31]}"#,
  ] {
    #expect(throws: ReaderError.invalidResponse) { try status(invalid) }
  }
}
