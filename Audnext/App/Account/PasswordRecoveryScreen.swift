import SwiftUI

struct PasswordRecoveryScreen: View {
  let site: Site
  let existing: String
  let completed: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var username = ""
  @State private var password = ""
  @State private var confirmation = ""
  @State private var code = ""
  @State private var challenge: LoginChallenge?
  @State private var problem: String?
  @State private var confirming = false
  @State private var busy = false
  @State private var uncertain = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("用户名", text: $username).textContentType(.username)
          SecureField("43 位一次性恢复码", text: $code).textContentType(.oneTimeCode)
        } header: {
          Text(site.origin.value).textCase(nil)
        } footer: {
          Text("向站点管理员或已绑定的 Telegram 机器人获取一次性密码恢复码。请保留大小写、短横线和下划线。")
        }
        if site.origin.isLocalHTTP { StatusLine("局域网连接未加密，仅在可信的私人网络使用。") }
        Section {
          SecureField("设置新密码", text: $password).textContentType(.newPassword)
          SecureField("再次输入新密码", text: $confirmation).textContentType(.newPassword)
        } header: {
          Text("新密码")
        } footer: {
          Text("9 至 1024 个字符，不能包含汉字或换行。重设不会延长会员期限。")
        }
        if let problem { StatusLine(problem) }
        Section {
          if uncertain {
            Button("返回登录") { finish() }
          } else {
            Button("重设密码") {
              do {
                _ = try form()
                confirming = true
              } catch { problem = ReaderError.message(error) }
            }.disabled(username.isEmpty || password.isEmpty || confirmation.isEmpty || code.isEmpty)
          }
          if busy { ProgressView("正在重设密码") }
        }
      }
      .scrollContentBackground(.hidden)
      .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
      .scrollDismissesKeyboard(.interactively)
      .readerPage("找回密码")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
      }
      .onAppear { if username.isEmpty { username = existing } }
      .onChange(of: username) { before, _ in
        guard !before.isEmpty else { return }
        code = ""
        password = ""
        confirmation = ""
        problem = nil
        uncertain = false
      }
      .confirmationDialog("确认重设 \(username) 的密码？", isPresented: $confirming, titleVisibility: .visible) {
        Button("确认重设") { Task { await send() } }
      } message: {
        Text("站点会注销此账号所有设备上的登录和播放会话。随后请使用新密码登录。")
      }
      .sheet(item: $challenge) { value in
        VerificationSheet(challenge: value) { result in
          switch result {
          case .success(let proof): Task { await send(proof: proof) }
          case .failure(let error): problem = ReaderError.message(error)
          }
        }
      }
    }.interactiveDismissDisabled(busy)
  }

  private func form() throws -> PasswordRecovery {
    try PasswordRecovery(username: username, code: code, password: password, confirmation: confirmation)
  }

  private func finish() {
    password = ""
    confirmation = ""
    code = ""
    if !uncertain { completed(username.trimmingCharacters(in: .whitespacesAndNewlines)) }
    dismiss()
  }

  private func send(proof: VerificationProof? = nil) async {
    guard !busy else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      try await form().submit(to: site, proof: proof)
      finish()
    } catch {
      let failure = error as? ReaderError
      if proof == nil, failure?.code == "GEETEST_REQUIRED" || failure?.code == "GEETEST_CHANGED" {
        do {
          guard let config = try await site.rules().geetest, config.scenes.recover != nil else {
            throw ReaderError.explanation("站点验证规则已修改，请重新连接。")
          }
          challenge = try await LoginChallenge(site: site, rules: config, scene: .recover)
        } catch { problem = ReaderError.message(error) }
      } else if case .server(404, _, _) = failure {
        problem = "此站点暂不支持使用恢复码重设密码。"
      } else if failure?.canRetry == true || failure == .invalidResponse {
        uncertain = true
        problem = "未收到站点的确认。恢复码只能用一次，请先返回登录页，尝试用新密码登录。"
      } else {
        problem = ReaderError.message(error)
      }
    }
  }
}
