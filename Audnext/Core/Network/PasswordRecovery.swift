import Foundation

/// Only a human-approved reset submits the one-time code. The password,
/// proof and recovery code never enter the account vault or a retry queue.
struct PasswordRecovery: Sendable {
  let username: String
  private let code: String
  private let password: String

  init(username: String, code: String, password: String, confirmation: String) throws {
    let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
    let token = code.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...128).contains(name.unicodeScalars.count), name.rangeOfCharacter(from: .newlines) == nil,
      !name.contains("\0")
    else { throw ReaderError.explanation("请输入有效的用户名。") }
    guard Credentials.valid(token) else { throw ReaderError.explanation("请填写完整的 43 位一次性恢复码，注意大小写。") }
    guard (9...1024).contains(password.unicodeScalars.count), !password.contains("\0"),
      password.rangeOfCharacter(from: .newlines) == nil,
      password.range(of: #"\p{Script=Han}"#, options: .regularExpression) == nil
    else { throw ReaderError.explanation("新密码需 9 至 1024 个字符，不能包含汉字或换行。") }
    guard password.utf8.elementsEqual(confirmation.utf8) else {
      throw ReaderError.explanation("两次输入的新密码不一致。")
    }
    self.username = name
    self.code = token
    self.password = password
  }

  func submit(to site: Site, proof: VerificationProof? = nil) async throws {
    struct Form: Encodable {
      let username: String
      let code: String
      let password: String
      let geetest: VerificationProof?
    }
    try proof?.validate()
    let body = try Wire.encode(Form(username: username, code: code, password: password, geetest: proof))
    let request = Request(.post, "auth/recover", body: body, status: 204)
    let response = try await site.send(request, cookie: nil)
    if response.status == 401 || response.status == 409 {
      throw ReaderError.explanation("账号或恢复码无效、已用或已过期，请联系管理员获取新码。")
    }
    _ = try response.check(request.status)
    // The reset has succeeded even if the local Keychain just became
    // inaccessible. Never tell the reader to submit a consumed code again.
    try? AccountVault(store: site.store).passwordReset(at: site.origin, username: username)
  }
}
