import Foundation

enum EmailCode {
  static func digits(_ value: String) -> String {
    String(
      value.compactMap { character -> String? in
        guard character.isNumber, let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
        return String(digit)
      }.joined().prefix(6)
    )
  }

  static func checked(_ code: String) throws -> String {
    guard code.utf8.count == 6 && code.utf8.allSatisfy({ (48...57).contains($0) }) else {
      throw ReaderError.explanation("请输入六位邮箱验证码。")
    }
    return code
  }

  static func address(_ email: String) throws -> String {
    let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = address.split(separator: "@", omittingEmptySubsequences: false)
    guard address.utf8.count <= 254, parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
      !address.contains(where: \.isWhitespace), address.rangeOfCharacter(from: .controlCharacters) == nil
    else {
      throw ReaderError.explanation("请填写有效的邮箱地址。")
    }
    return address
  }
}

struct RegistrationForm: Sendable {
  var username = ""
  var password = ""
  var confirmation = ""
  var invite = ""
  var telegram = ""
  var email = ""
  var code = ""

  func request(_ scene: VerificationScene, rules: SiteRules, proof: VerificationProof?) throws -> Request {
    struct Payload: Encodable {
      let username: String?
      let password: String?
      let invite: String?
      let telegram: LoginForm.Telegram?
      let email: String?
      let emailCode: String?
      let geetest: VerificationProof?
    }
    guard rules.canRegister, scene == .join || scene == .registrationCode else {
      throw ReaderError.explanation("此站点暂未开放注册。")
    }
    try proof?.validate()
    let joining = scene == .join
    let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
    if joining {
      guard (6...128).contains(name.unicodeScalars.count), (6...1024).contains(password.unicodeScalars.count),
        name.rangeOfCharacter(from: .newlines) == nil, password.rangeOfCharacter(from: .newlines) == nil,
        !name.contains("\0"), !password.contains("\0")
      else {
        throw ReaderError.explanation("用户名需为 6 至 128 个字符，密码需为 6 至 1024 个字符。")
      }
      if name.range(of: #"\p{Script=Han}"#, options: .regularExpression) != nil {
        throw ReaderError.explanation("用户名不能包含汉字。")
      }
      if password.range(of: #"\p{Script=Han}"#, options: .regularExpression) != nil {
        throw ReaderError.explanation("密码不能包含汉字。")
      }
      guard password == confirmation else { throw ReaderError.explanation("两次输入的密码不一致。") }
    }
    let token = invite.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty || rules.registration != "invite" else { throw ReaderError.explanation("请填写邀请码。") }
    let binding = rules.telegramBot != nil ? try LoginForm.Telegram(telegram) : nil
    let address = rules.registrationEmailRequired == true ? try EmailCode.address(email) : nil
    guard joining || address != nil else { throw ReaderError.invalidResponse }
    let digits = joining && address != nil ? try EmailCode.checked(code) : nil
    let body = Payload(
      username: joining ? name : nil,
      password: joining ? password : nil,
      invite: token.isEmpty ? nil : token,
      telegram: binding,
      email: address,
      emailCode: digits,
      geetest: proof
    )
    return Request(
      .post,
      joining ? "auth/join" : "auth/registration-code",
      body: try Wire.encode(body),
      status: joining ? 201 : 204
    )
  }
}

extension Site {
  func register(
    _ form: RegistrationForm,
    action: VerificationScene,
    rules: SiteRules,
    proof: VerificationProof?
  ) async throws {
    let request = try form.request(action, rules: rules, proof: proof)
    let response = try await send(request, cookie: nil)
    let body = try response.check(request.status)
    if action == .join {
      struct Receipt: Decodable { let userId: ReaderID }
      let account = try Wire.decode(Receipt.self, from: body)
      guard !account.userId.isEmpty else { throw ReaderError.invalidResponse }
    }
  }
}

struct EmailStatus: Decodable, Sendable {
  let email: String?
  let pendingEmail: String?
  let enabled: Bool
  let deliveryAvailable: Bool
}

extension ReaderAPI {
  func emailStatus() async throws -> EmailStatus { try await get("me/email") }

  func updateEmail(_ email: String?, enabled: Bool) async throws -> EmailStatus {
    struct Change: Encodable {
      let email: String?
      let enabled: Bool
      enum CodingKeys: String, CodingKey { case email, enabled }
      func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(email, forKey: .email)
        try container.encode(enabled, forKey: .enabled)
      }
    }
    let payload = Change(email: try email.map(EmailCode.address), enabled: enabled)
    return try await send(Request(.put, "me/email", body: Wire.encode(payload)))
  }

  func resendEmail() async throws { try await perform(Request(.post, "me/email/resend", status: 204)) }

  func verifyEmail(_ code: String) async throws {
    let data = try Wire.encode(["code": EmailCode.checked(code)])
    try await perform(Request(.post, "me/email/verify", body: data, status: 204))
  }
}
