import SwiftUI

struct EmailScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var state: EmailStatus?
  @State private var email = ""
  @State private var code = ""
  @State private var problem: String?
  @State private var busy = false
  @State private var removing = false
  @State private var sent = Date.distantPast

  var body: some View {
    Form {
      if let problem { StatusLine(problem) { Task { await load() } } }
      if let state {
        Section {
          Text(state.email ?? "当前未绑定邮箱").textSelection(.enabled)
          if let address = state.email {
            Toggle(
              "接收邮件提醒",
              isOn: Binding(
                get: { state.enabled },
                set: { value in
                  Task { await update(address, enabled: value) }
                }
              )
            )
          }
          if !state.deliveryAvailable { Text("站点暂时无法发送验证邮件。").font(.footnote).foregroundStyle(Color.rust) }
        }
        if let pending = state.pendingEmail { verify(pending, available: state.deliveryAvailable) }
        Section(state.email == nil ? "绑定新邮箱" : "更换邮箱") {
          TextField("邮箱地址", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
          Button("发送验证码") { Task { await update(email, enabled: true) } }
            .disabled(!state.deliveryAvailable || !email.contains("@"))
        }
        if state.email != nil || state.pendingEmail != nil {
          Button("移除绑定与待验证邮箱", role: .destructive) { removing = true }
        }
      } else if problem == nil {
        ProgressView()
      }
    }
    .disabled(busy)
    .scrollContentBackground(.hidden)
    .readerPage("邮箱与提醒")
    .task { await load() }
    .confirmationDialog("移除邮箱后将停止邮件提醒。", isPresented: $removing, titleVisibility: .visible) {
      Button("移除邮箱", role: .destructive) { Task { await update(nil, enabled: false) } }
    }
  }

  private func verify(_ pending: String, available: Bool) -> some View {
    Section("待验证邮箱") {
      Text(pending).textSelection(.enabled)
      EmailCodeField(code: $code).onChange(of: code) { problem = nil }
      HStack {
        Button("验证") { Task { await verifyCode(resend: false) } }.disabled(code.count != 6)
        Spacer()
        TimelineView(.periodic(from: .now, by: 1)) { tick in
          let wait = Int(ceil(sent.timeIntervalSince(tick.date)))
          Button(wait > 0 ? "\(wait) 秒后重发" : "重新发送验证码") {
            Task { await verifyCode(resend: true) }
          }.disabled(wait > 0 || !available)
        }
      }.buttonStyle(.borderless)
    }
  }

  private func load() async {
    do { state = try await reader.api.emailStatus(); problem = nil } catch {
      if !Task.isCancelled { problem = ReaderError.message(error) }
    }
  }

  private func update(_ address: String?, enabled: Bool) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let result = try await reader.api.updateEmail(address, enabled: enabled)
      if result.pendingEmail != nil && result.pendingEmail != state?.pendingEmail {
        sent = Date().addingTimeInterval(60)
      }
      state = result
      email = ""
      code = ""
      problem = nil
      reader.message = address == nil ? "已移除邮箱。" : result.pendingEmail == nil ? "邮件提醒已更新。" : "请查收邮箱验证码。"
    } catch { problem = ReaderError.message(error) }
  }

  private func verifyCode(resend: Bool) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      if resend {
        try await reader.api.resendEmail()
        sent = Date().addingTimeInterval(60)
        reader.message = "验证码已发送。"
      } else {
        try await reader.api.verifyEmail(code)
        reader.message = "邮箱已验证。"
      }
      code = ""
      await load()
    } catch { problem = ReaderError.message(error) }
  }
}
