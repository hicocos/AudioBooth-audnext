import SwiftUI

struct SignInScreen: View {
  @Environment(AppModel.self) private var model
  @State private var address = ""
  @State private var username = ""
  @State private var password = ""
  @State private var code = ""
  @State private var needsCode = false
  @State private var remember = true
  @State private var checking = false
  @State private var site: Site?
  @State private var rules: SiteRules?
  @State private var challenge: LoginChallenge?
  @State private var confirmDevice = false
  @State private var registering = false
  @State private var recovering = false
  @State private var renewing = false
  @State private var accountNotice: String?
  @State private var noticeAccount: String?
  @State private var scanning = false
  @State private var created: String?
  @State private var newDevice = false
  @State private var showPassword = false
  @State private var needsProof = false
  @FocusState private var focused: Field?
  @Environment(\.verticalSizeClass) private var vertical
  private enum Field { case site, username, password, code }

  private var working: Bool { checking || model.busy }

  var body: some View {
    GeometryReader { geometry in
      let height = vertical == .compact ? 140 : min(330, max(225, geometry.size.height * 0.35))
      ScrollView {
        VStack(spacing: 0) {
          hero(height: height)
          VStack(alignment: .leading, spacing: 22) {
            if let site, let rules { credentials(site, rules: rules) } else { connection }
            if let problem = model.problem { StatusLine(problem) }
            if model.retryRestore, site == nil {
              Button("重新连接上次的站点") { Task { await model.restore() } }
                .frame(maxWidth: .infinity)
            }
          }
          .padding(.horizontal, 24)
          .padding(.top, 30)
          .padding(.bottom, 30)
          .frame(maxWidth: 540)
        }
        .frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
    }
    .ignoresSafeArea(edges: .top)
    .background(Color.paper)
    .foregroundStyle(Color.ink)
    .disabled(working)
    .onAppear {
      if address.isEmpty { address = model.lastSite }
      if username.isEmpty { username = model.suggestedUser }
      model.refreshProfiles()
    }
    .onChange(of: model.lastSite) { _, selected in
      if site == nil { address = selected; username = model.suggestedUser }
    }
    .onChange(of: username) {
      if username != noticeAccount { accountNotice = nil }
      needsCode = false
      code = ""
      newDevice = false
      model.problem = nil
    }
    .onChange(of: code) {
      if !code.isEmpty { model.problem = nil }
    }
    .sheet(isPresented: $scanning) {
      SiteScanner { origin in
        if address != origin.value { username = ""; password = ""; code = ""; needsCode = false }
        address = origin.value
        model.problem = nil
      }
    }
    .sheet(isPresented: $registering) {
      if let site, let rules {
        RegistrationScreen(site: site, rules: rules, existing: username) { name in
          username = name
          password = ""
          needsCode = false
          code = ""
          created = name
          focused = .password
        }
      }
    }
    .sheet(isPresented: $recovering) {
      if let site {
        PasswordRecoveryScreen(site: site, existing: username) { name in
          accountUpdated(name, message: "密码已重设，请用新密码登录。")
        }
      }
    }
    .sheet(isPresented: $renewing) {
      if let site {
        RenewalScreen(site: site, username: username, password: password) { name, note in
          accountUpdated(name, message: note + "请重新登录。")
        }
      }
    }
    .sheet(item: $challenge) { challenge in
      VerificationSheet(challenge: challenge) { result in
        switch result {
        case .success(let proof): Task { await login(proof: proof) }
        case .failure(let error): model.problem = ReaderError.message(error)
        }
      }
    }
    .alert("重新登记这台 iPhone？", isPresented: $confirmDevice) {
      Button("重新登记") {
        newDevice = true
        Task { await login() }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("站点不再接受原设备号。继续会使用一个新的设备名额，原设备未同步的记录会保留在本机。")
    }
  }

  private func hero(height: CGFloat) -> some View {
    Color.clear.frame(height: height)
      .overlay {
        GeometryReader { geometry in
          Image("Coast")
            .resizable().scaledToFill()
            .frame(width: geometry.size.width, height: height, alignment: .center)
            .clipped()
            .accessibilityHidden(true)
        }
      }
      .overlay {
        LinearGradient(
          colors: [.black.opacity(0.03), .clear, Color.black.opacity(0.3)],
          startPoint: .top,
          endPoint: .bottom
        )
      }
      .overlay(alignment: .bottomLeading) {
        HStack(spacing: 9) {
          Image("CloudMark").resizable().scaledToFit().frame(width: 50)
          Text("Audnext").font(.system(size: 32, weight: .bold, design: .rounded)).foregroundStyle(.white)
        }
        .padding(.horizontal, 23)
        .padding(.bottom, 21)
      }
  }

  @ViewBuilder
  private var connection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("连接听书站点").font(.title.bold())
      Text("输入站点地址，使用已有账号继续收听。")
        .font(.subheadline).foregroundStyle(Color.muted)
    }
    input("站点地址", icon: "globe") {
      TextField("站点地址", text: $address, prompt: Text(verbatim: "https://books.example.org"))
        .keyboardType(.URL).textContentType(.URL)
        .focused($focused, equals: .site).submitLabel(.go)
        .onSubmit { Task { await connect() } }
      SymbolButton("扫描站点二维码", "qrcode.viewfinder") {
        focused = nil; scanning = true
      }
    }
    Button {
      Task { await connect() }
    } label: {
      if checking { ProgressView().tint(Color.onForest) } else { Label("连接站点", systemImage: "arrow.right") }
    }
    .buttonStyle(PrimaryButtonStyle())
    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    Label("默认使用 HTTPS。家庭 NAS 可手动输入带 http:// 的私有 IP 地址。", systemImage: "lock.shield")
      .font(.footnote).foregroundStyle(Color.muted)
    if !model.profiles.isEmpty {
      RecentAccounts { entry in
        username = entry.username
        address = entry.site
        password = ""
        await model.switchAccount(to: entry)
        if model.reader == nil && !model.retryRestore && !entry.hasSession { await connect() }
      }
    }
  }

  private func input<Content: View>(_ label: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(label).font(.subheadline.weight(.semibold))
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(Color.muted).frame(width: 20).accessibilityHidden(true)
        content()
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
          .accessibilityLabel(label)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 52)
      .background(Color.card, in: RoundedRectangle(cornerRadius: 14))
      .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.rule, lineWidth: 1) }
    }
  }

  @ViewBuilder
  private func credentials(_ site: Site, rules: SiteRules) -> some View {
    HStack(alignment: .center) {
      VStack(alignment: .leading, spacing: 6) {
        Text(rules.name).font(.title2.bold()).lineLimit(2)
        Label(site.origin.value, systemImage: site.origin.isLocalHTTP ? "lock.open" : "lock.fill")
          .font(.footnote).foregroundStyle(site.origin.isLocalHTTP ? Color.rust : Color.muted).textSelection(.enabled)
        if site.origin.isLocalHTTP { Text("局域网 · 未加密").font(.caption.bold()).foregroundStyle(Color.rust) }
      }
      Spacer()
      Button("切换") { switchSite() }
        .font(.subheadline.weight(.medium)).buttonStyle(.bordered)
    }
    if !rules.webPlayback {
      StatusLine("当前站点未开放同源播放。登录后可以浏览书库和管理收藏。")
    }
    if let accountNotice {
      Label(accountNotice, systemImage: "checkmark.circle")
        .font(.subheadline).foregroundStyle(Color.forest)
    }
    input("账号", icon: "person") {
      TextField("请输入用户名", text: $username)
        .textContentType(.username)
        .focused($focused, equals: .username)
        .submitLabel(.next)
        .onSubmit { focused = .password }
    }
    input("密码", icon: "lock") {
      Group {
        if showPassword { TextField("请输入密码", text: $password) } else { SecureField("请输入密码", text: $password) }
      }
      .textContentType(.password)
      .focused($focused, equals: .password)
      .submitLabel(needsCode ? .next : .go)
      .onSubmit {
        if needsCode { focused = .code } else { Task { await login() } }
      }
      Button {
        showPassword.toggle()
      } label: {
        Image(systemName: showPassword ? "eye.slash" : "eye")
          .foregroundStyle(Color.muted)
          .frame(width: 32, height: 44)
      }
      .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
    }
    if needsCode {
      VStack(alignment: .leading, spacing: 8) {
        input("Telegram 绑定码", icon: "number") {
          SecureField("12 位绑定码", text: $code)
            .textContentType(.oneTimeCode).focused($focused, equals: .code)
            .submitLabel(.go)
            .onSubmit { Task { await login() } }
        }
        Button("已在网页绑定，返回普通登录") {
          code = ""
          needsCode = false
          model.problem = nil
          focused = .password
        }.font(.subheadline)
        if let bot = rules.bot {
          Text("私聊 @\(bot) 获取绑定码。").textSelection(.enabled)
            .font(.footnote).foregroundStyle(Color.muted)
        }
      }
    }
    if created == username { Text("账号已创建，请输入密码登录。").font(.footnote).foregroundStyle(Color.forest) }
    Toggle("在这台 iPhone 上保持登录", isOn: $remember).font(.subheadline)
    Button {
      Task { await login() }
    } label: {
      if working { ProgressView().tint(Color.onForest) } else { Text(needsCode ? "绑定并登录" : "登录") }
    }
    .buttonStyle(PrimaryButtonStyle())
    .disabled(username.isEmpty || password.isEmpty || needsCode && code.isEmpty)
    HStack(spacing: 15) {
      Button("找回密码") {
        focused = nil; showPassword = false; password = ""; recovering = true
      }.frame(minHeight: 44)
      Spacer()
      Button("账号续期") {
        focused = nil; showPassword = false; renewing = true
      }.frame(minHeight: 44)
    }.font(.subheadline.weight(.medium))
    if rules.canRegister && !needsCode {
      Button("注册读者账号") {
        focused = nil; registering = true
      }.frame(maxWidth: .infinity)
    }
  }

  private func accountUpdated(_ name: String, message: String) {
    username = name
    noticeAccount = name
    accountNotice = message
    password = ""
    code = ""
    needsCode = false
    newDevice = false
    created = nil
    model.problem = nil
    model.refreshProfiles()
    focused = .password
  }

  private func switchSite() {
    accountNotice = nil
    noticeAccount = nil
    created = nil
    rules = nil
    site = nil
    username = ""
    password = ""
    showPassword = false
    needsCode = false
    code = ""
    needsProof = false
    newDevice = false
    model.problem = nil
    focused = .site
  }

  private func connect() async {
    guard !working else { return }
    checking = true
    focused = nil
    model.problem = nil
    defer { checking = false }
    do {
      let site = model.site(at: try Origin(address))
      if !site.permitted {
        model.network.request(site.origin) { await connect() }
        return
      }
      let rules = try await site.rules()
      self.site = site
      self.rules = rules
      address = site.origin.value
      needsProof = rules.geetest?.scenes.login?.after == 0
      focused = .username
    } catch {
      model.problem = ReaderError.message(error)
    }
  }

  private func login(proof: VerificationProof? = nil) async {
    guard let site, let rules, !working else { return }
    if !site.permitted {
      model.network.request(site.origin) { await login() }
      return
    }
    checking = true
    focused = nil
    showPassword = false
    accountNotice = nil
    model.problem = nil
    defer { checking = false }
    do {
      if needsProof, proof == nil {
        try await verify(site)
        return
      }
      try await model.signIn(
        site: site,
        rules: rules,
        username: username,
        password: password,
        code: needsCode ? code : nil,
        proof: proof,
        newDevice: newDevice,
        remember: remember
      )
      password = ""
      code = ""
    } catch {
      let failure = error as? ReaderError
      switch failure?.code {
      case "GEETEST_REQUIRED", "GEETEST_CHANGED":
        needsProof = true
        do { try await verify(site) } catch { model.problem = ReaderError.message(error) }
        return
      case "TELEGRAM_BINDING_REQUIRED" where failure?.isForbidden == true, "TELEGRAM_PROOF_INVALID" where needsCode:
        needsCode = true
        code = ""
        focused = .code
      case _ where failure?.isUnauthorized == true, "TELEGRAM_ALREADY_BOUND":
        code = ""
        needsCode = false
      case "DEVICE_CHANGED":
        confirmDevice = true
      default: break
      }
      model.problem = ReaderError.message(error)
    }
  }

  private func verify(_ site: Site) async throws {
    let current = try await site.rules()
    self.rules = current
    guard let config = current.geetest, config.scenes.login != nil else {
      needsProof = false
      throw ReaderError.explanation("站点验证设置已变化，请重新登录。")
    }
    challenge = try await LoginChallenge(site: site, rules: config)
  }
}
