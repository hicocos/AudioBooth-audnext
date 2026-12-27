import Foundation
import Testing

@testable import AudnextCore

@Test func registrationCodeDoesNotSendPassword() async throws {
  let stub = Stub { request, _ in
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
    let data = try #require(request.httpBody)
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let telegram = try #require(body["telegram"] as? [String: String])
    #expect(telegram["code"] == "ABCD2345EFGH")
    #expect(body["email"] as? String == "listener@example.org")
    if request.url?.path.hasSuffix("registration-code") == true {
      #expect(body["username"] == nil && body["password"] == nil && body["email_code"] == nil)
      return Response(204)
    }
    #expect(request.url?.path.hasSuffix("join") == true)
    #expect(body["email_code"] as? String == "017009")
    #expect(body["username"] as? String == "listener")
    #expect(body["password"] as? String == "sample-only")
    return Response(201, data: Data("{\"user_id\":\"\(ReaderID())\"}".utf8))
  }
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let json = """
    {"name":"测试","setup_required":false,"maintenance":false,"web_playback":true,
    "registration":"invite","registration_email_required":true,"telegram_bot":"ExampleBot"}
    """
  let rules: SiteRules = try Wire.decode(from: Data(json.utf8))
  var form = RegistrationForm(
    username: " listener ",
    password: "sample-only",
    confirmation: "sample-only",
    invite: String(repeating: "a", count: 43),
    telegram: "ab-cd 2345-eFGH",
    email: "listener@example.org"
  )
  try await site.register(form, action: .registrationCode, rules: rules, proof: nil)
  #expect(throws: ReaderError.self) { try form.request(.join, rules: rules, proof: nil) }
  form.code = EmailCode.digits("０ １７-００９")
  try await site.register(form, action: .join, rules: rules, proof: nil)
  #expect(await stub.all().count == 2)
}

@Test func avatarPermitAndPhotoAreSeparateRequests() async throws {
  let avatar = ReaderID()
  let token = String(repeating: "a", count: 43)
  let image = Data([0xff, 0xd8, 0, 1, 2, 0xff, 0xd9])
  let stub = Stub { request, _ in
    if request.url?.path.hasSuffix("authorize") == true {
      #expect(request.httpBody == Data("{}".utf8))
      #expect(request.value(forHTTPHeaderField: "X-Avatar-Upload") == nil)
      return Response(200, data: Data("{\"upload_token\":\"\(token)\"}".utf8))
    }
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
    #expect(request.value(forHTTPHeaderField: "X-Avatar-Upload") == token)
    #expect(request.httpBody == image)
    return Response(200, data: Data("{\"avatar_id\":\"\(avatar)\"}".utf8))
  }
  let api = try Fixture.client(stub)
  #expect(try await api.saveAvatar(jpeg: image, proof: nil) == avatar)
  #expect(throws: ReaderError.invalidResponse) { try AvatarUpload(jpeg: image, permit: token + "\r") }
  let upload = try AvatarUpload(jpeg: image, permit: token)
  #expect(throws: ReaderError.invalidResponse) {
    try Request(.put, "me/email", avatar: upload).make(origin: Fixture.origin, cookie: "present")
  }
}

@Test func emailRemovalSendsExplicitNull() async throws {
  let api = try Fixture.client(
    Stub { request, _ in
      let data = try #require(request.httpBody)
      let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      #expect(payload["email"] is NSNull)
      #expect(payload["enabled"] as? Bool == false)
      return Response(200, data: Data(#"{"enabled":false,"delivery_available":true}"#.utf8))
    }
  )
  let status = try await api.updateEmail(nil, enabled: false)
  #expect(!status.enabled && status.pendingEmail == nil)
  #expect(throws: ReaderError.self) { try EmailCode.checked("12345") }
}

@Test func accountCreationRulesDoNotBlockLegacySignIn() throws {
  let rules: SiteRules = try Wire.decode(
    from: Data(
      """
      {"name":"测试","setup_required":false,"maintenance":false,"web_playback":true,"registration":"open"}
      """.utf8
    )
  )
  var form = RegistrationForm(username: "用户名sample", password: "sample123", confirmation: "sample123")
  #expect(throws: ReaderError.explanation("用户名不能包含汉字。")) { try form.request(.join, rules: rules, proof: nil) }
  form.username = "listener"
  form.password = "sample密码"
  form.confirmation = form.password
  #expect(throws: ReaderError.explanation("密码不能包含汉字。")) { try form.request(.join, rules: rules, proof: nil) }
  let legacy = try LoginForm(username: "读者", password: form.password, device: nil, code: nil, proof: nil)
  #expect(legacy.username == "读者" && legacy.password == form.password)
}

@Test @MainActor func appearanceIsExplicitScopedAndRefusesLateOrInvalidChanges() async throws {
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let settings = ReaderSettings(scope: "first", store: defaults)
  let remote = AccountAppearance(theme: "dark", fontSize: 125)
  let original = settings.appearance
  #expect(original == AccountAppearance(theme: "system", fontSize: 100))
  settings.blueAccent = true
  let stub = Stub { request, _ in
    if request.httpMethod == "PUT" {
      #expect(request.url?.path == "/api/v1/me/preferences")
      let payload = try #require(request.httpBody)
      #expect(payload == (try Wire.encode(remote)))
      return Response(200, data: payload)
    }
    let raw =
      #"{"username":"人","administrator":false,"limits":{"device_limit":4,"playback_limit":2,"sync_batch":10},"preferences":{"theme":"dark","font_size":125}}"#
    return Response(200, data: Data(raw.utf8))
  }
  let api = try Fixture.client(stub)
  let value = try await api.readAppearance()
  #expect(value == remote)
  try settings.apply(value, replacing: original)
  try await api.saveAppearance(value)
  #expect(ReaderSettings(scope: "first", store: defaults).appearance == remote)
  #expect(ReaderSettings(scope: "other", store: defaults).appearance == original)
  #expect(settings.blueAccent)
  #expect(throws: ReaderError.self) { try settings.apply(original, replacing: original) }
  for invalid in [AccountAppearance(theme: "white", fontSize: 120), AccountAppearance(theme: "light", fontSize: 151)] {
    #expect(throws: ReaderError.invalidResponse) { try settings.apply(invalid, replacing: value) }
    await #expect(throws: ReaderError.invalidResponse) { try await api.saveAppearance(invalid) }
  }
  #expect(settings.appearance == remote && settings.blueAccent)
  #expect(await stub.all().count == 2)
}
