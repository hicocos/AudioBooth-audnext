import SwiftUI

/// One text field preserves iOS verification-code suggestions, paste and
/// VoiceOver. The six cells are only a visual rendering of its value.
struct EmailCodeField: View {
  @Binding var code: String
  @FocusState private var active: Bool

  var body: some View {
    let digits = Array(code)
    ZStack {
      HStack(spacing: 7) {
        ForEach(0..<6, id: \.self) { index in
          let focused = active && index == min(5, digits.count)
          Text(digits.indices.contains(index) ? String(digits[index]) : " ")
            .font(.title2.monospacedDigit().weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
              RoundedRectangle(cornerRadius: 10).stroke(focused ? Color.forest : Color.rule, lineWidth: focused ? 2 : 1)
            }
        }
      }.accessibilityHidden(true)
      TextField("", text: Binding(get: { code }, set: { code = EmailCode.digits($0) }))
        .textContentType(.oneTimeCode).keyboardType(.numberPad).focused($active)
        .autocorrectionDisabled().foregroundStyle(.clear).tint(.clear)
        .frame(height: 48).accessibilityLabel("六位邮箱验证码")
    }
    .contentShape(Rectangle())
    .onTapGesture { active = true }
    .onChange(of: code) { if code.count == 6 { active = false } }
  }
}

struct RegistrationScreen: View {
  @Environment(\.dismiss) private var dismiss
  let site: Site
  let rules: SiteRules
  let existing: String
  let registered: (String) -> Void
  @State private var form = RegistrationForm()
  @State private var challenge: LoginChallenge?
  @State private var scene = VerificationScene.join
  @State private var problem: String?
  @State private var status: String?
  @State private var busy = false
  @State private var resend = Date.distantPast

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("用户名", text: $form.username).textContentType(.username)
          SecureField("设置密码", text: $form.password).textContentType(.newPassword)
          SecureField("再次输入密码", text: $form.confirmation).textContentType(.newPassword)
        } header: {
          Text(site.origin.value).textCase(nil)
        } footer: {
          Text("用户名与密码各至少 6 个字符，均不能包含汉字。")
        }
        Section {
          SecureField(rules.registration == "invite" ? "邀请码" : "邀请码（可选）", text: $form.invite)
          if let bot = rules.telegramBot {
            SecureField("12 位 Telegram 绑定码", text: $form.telegram).onChange(of: form.telegram) { problem = nil }
            Text("请私聊 @\(bot) 获取绑定码。").font(.footnote).foregroundStyle(Color.muted).textSelection(.enabled)
          }
        }
        if rules.registrationEmailRequired == true { email }
        if let problem { StatusLine(problem) }
        if let status { Text(status).font(.subheadline).foregroundStyle(Color.forest) }
        Section {
          Button {
            Task { await submit(.join) }
          } label: {
            if busy { ProgressView().frame(maxWidth: .infinity) } else { Text("创建账号").frame(maxWidth: .infinity) }
          }.disabled(
            form.username.isEmpty || form.password.isEmpty || form.confirmation.isEmpty
              || (rules.registrationEmailRequired == true && form.code.count != 6)
          )
        }
      }
      .scrollContentBackground(.hidden)
      .textInputAutocapitalization(.never).autocorrectionDisabled()
      .disabled(busy)
      .readerPage("注册读者账号")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
      .onAppear { if form.username.isEmpty { form.username = existing } }
      .sheet(item: $challenge) { challenge in
        VerificationSheet(challenge: challenge) { result in
          switch result {
          case .success(let proof): Task { await submit(scene, proof: proof) }
          case .failure(let error): problem = ReaderError.message(error)
          }
        }
      }
    }.interactiveDismissDisabled(busy)
  }

  private var email: some View {
    Section("邮箱验证") {
      TextField("邮箱地址", text: $form.email).textContentType(.emailAddress).keyboardType(.emailAddress)
        .onChange(of: form.email) {
          form.code = ""; status = nil
        }
      TimelineView(.periodic(from: .now, by: 1)) { tick in
        let wait = Int(ceil(resend.timeIntervalSince(tick.date)))
        Button(wait > 0 ? "\(wait) 秒后可重新发送" : "发送验证码") {
          Task { await submit(.registrationCode) }
        }.disabled(wait > 0 || !form.email.contains("@"))
      }
      EmailCodeField(code: $form.code).onChange(of: form.code) { problem = nil }
    }
  }

  private func submit(_ action: VerificationScene, proof: VerificationProof? = nil) async {
    guard !busy else { return }
    busy = true
    status = nil
    problem = nil
    defer { busy = false }
    do {
      try await site.register(form, action: action, rules: rules, proof: proof)
      if action == .registrationCode {
        resend = Date().addingTimeInterval(60)
        status = "验证码已发送，请查收邮件。"
        form.code = ""
      } else {
        let name = form.username.trimmingCharacters(in: .whitespacesAndNewlines)
        form = RegistrationForm()
        registered(name)
        dismiss()
      }
    } catch {
      if (error as? ReaderError)?.code == "GEETEST_REQUIRED", proof == nil {
        do {
          let fresh = try await site.rules()
          guard let config = fresh.geetest, config.scenes[action] != nil else {
            throw ReaderError.explanation("站点验证规则已修改，请重新连接。")
          }
          scene = action
          challenge = try await LoginChallenge(site: site, rules: config, scene: action)
        } catch { problem = ReaderError.message(error) }
      } else {
        problem = ReaderError.message(error)
      }
    }
  }
}
