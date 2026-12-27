import SwiftUI

/// Only the final, explicit confirmation can redeem a code or spend points.
struct RenewalScreen: View {
  let site: Site
  let api: ReaderAPI?
  let completed: (String, String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var username: String
  @State private var password: String
  @State private var raw = ""
  @State private var suffix = ""
  @State private var method = Method.voucher
  @State private var wallet: MembershipWallet?
  @State private var quote: RenewalSubmission?
  @State private var pending: RenewalSubmission?
  @State private var confirming = false
  @State private var forgetting = false
  @State private var problem: String?
  @State private var busy = false
  @State private var challenge: LoginChallenge?
  @State private var verifying: Action?

  private enum Method: Hashable { case voucher, points }
  private enum Action {
    case preview, wallet
    case confirm(RenewalSubmission)
  }

  init(
    site: Site,
    username: String,
    password: String = "",
    api: ReaderAPI? = nil,
    completed: @escaping (String, String) -> Void
  ) {
    self.site = site
    self.api = api
    self.completed = completed
    _username = State(initialValue: username)
    _password = State(initialValue: api == nil ? password : "")
  }

  private var name: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var needsIdentity: Bool { api == nil && (name.isEmpty || password.isEmpty) }
  private var order: RenewalSubmission? { pending ?? quote }

  var body: some View {
    NavigationStack {
      Form {
        account
        if let problem { StatusLine(problem) }
        if busy { ProgressView("正在联系站点") }
        if let order {
          review(order)
        } else {
          if api == nil {
            Picker("续期方式", selection: $method) {
              Text("续期码").tag(Method.voucher)
              Text("积分续期").tag(Method.points)
            }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
          }
          if method == .voucher { voucher } else { points }
          if api == nil {
            Section {
              Button("核对上次申请") { readPending(showEmpty: true) }.disabled(name.isEmpty)
            } footer: {
              Text("上次确认时遇到断网，可在本机找回原申请。核对不会自动扣分或兑换。")
            }
          }
        }
      }
      .scrollContentBackground(.hidden)
      .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
      .scrollDismissesKeyboard(.interactively)
      .readerPage(api == nil ? "账号续期" : "兑换续期码")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) }
      }
      .onAppear { if api != nil { readPending(showEmpty: false) } }
      .onChange(of: username) {
        password = ""
        pending = nil
        reset()
      }
      .onChange(of: method) { reset() }
      .onChange(of: password) {
        wallet = nil; problem = nil
      }
      .onChange(of: raw) { if !raw.isEmpty { problem = nil } }
      .sheet(item: $challenge) { value in
        VerificationSheet(challenge: value) { result in
          switch result {
          case .success(let proof):
            if let action = verifying { Task { await submit(action, proof: proof) } }
          case .failure(let error): problem = ReaderError.message(error)
          }
          verifying = nil
        }
      }
      .confirmationDialog(
        "确认给 \(name) 续期？",
        isPresented: $confirming,
        titleVisibility: .visible,
        presenting: order
      ) { approved in
        Button(pending == nil ? "确认续期" : "重试原申请") { Task { await submit(.confirm(approved)) } }
      } message: { submitted in
        Text(summary(submitted))
      }
      .confirmationDialog("已在站点核对过结果？", isPresented: $forgetting, titleVisibility: .visible) {
        Button("清除本机待确认记录", role: .destructive) { forgetPending() }
      } message: {
        Text("清除记录无法撤销已完成的续期。发起新申请可能再次扣分或消耗续期码次数，请先核对会员期限与积分记录。")
      }
    }.interactiveDismissDisabled(busy)
  }

  private var account: some View {
    Section {
      if api == nil {
        TextField("用户名", text: $username).textContentType(.username)
        SecureField("当前密码", text: $password).textContentType(.password)
      } else {
        LabeledContent("当前账号", value: name)
      }
      if site.origin.isLocalHTTP { StatusLine("此连接未加密，仅在可信的私人网络使用。") }
    } header: {
      Text(site.origin.value).textCase(nil)
    } footer: {
      if api == nil {
        Text("限时读者到期后 7 天内仍可续期。到期后从兑换时起算，完成后请重新登录。")
      }
    }
  }

  private var voucher: some View {
    Section {
      SecureField("R-XXXX-XXXX-XXXX", text: $raw).textContentType(.oneTimeCode)
        .keyboardType(.asciiCapable).accessibilityLabel("续期码")
      Button("预览续期") { Task { await submit(.preview) } }.disabled(needsIdentity || raw.isEmpty)
    } header: {
      Text("续期码")
    } footer: {
      Text("请输入 R- 开头的续期码，可保留分组空格和短横线。预览不消耗次数或积分，仅最近一次预览有效。")
    }
  }

  @ViewBuilder private var points: some View {
    Section {
      if let wallet {
        LabeledContent("可用积分", value: wallet.balance.formatted())
        LabeledContent("会员状态", value: wallet.membershipStatus.label)
        if let end = wallet.membershipExpiresAt { dateRow("原有效期", end) }
        if wallet.membershipStatus == .grace, let end = wallet.graceEndsAt { dateRow("资料保留至", end) }
        if !wallet.enabled { Text("站点未开启积分续期。").foregroundStyle(Color.muted) }
      }
      Button(wallet == nil ? "查询余额与价格" : "刷新积分") { Task { await submit(.wallet) } }.disabled(needsIdentity)
    }
    if let wallet, wallet.price(days: 1) != nil {
      MembershipOffers(wallet: wallet) { chosen in
        do { quote = try access().points(chosen) } catch { problem = ReaderError.message(error) }
      }
    }
  }

  @ViewBuilder private func review(_ item: RenewalSubmission) -> some View {
    if pending != nil {
      Section {
        Text("上次提交后未收到完整回执。重试会沿用原申请编号，站点不会重复扣分或消耗次数。")
          .font(.subheadline)
        if case .points = item.kind {
          Button("核对积分流水") { Task { await submit(.wallet) } }.disabled(needsIdentity)
        }
      }
    }
    Section {
      switch item.kind {
      case .voucher(let offer):
        if !suffix.isEmpty { LabeledContent("续期码尾号", value: suffix) }
        if pending == nil || api != nil { dateRow("原有效期", offer.previousExpiry) }
        LabeledContent("续期内容", value: offer.days.map { "延长 \($0) 天" } ?? "转为长期会员")
        if let end = offer.membershipExpiresAt, pending == nil || api != nil { dateRow("预计有效至", end) }
        if pending == nil {
          TimelineView(.periodic(from: .now, by: 1)) { time in
            let remaining = max(0, min(300, Int(ceil(offer.validUntil.timeIntervalSince(time.date)))))
            if remaining > 0 {
              Button("确认兑换 · 还剩 \(remaining) 秒") { confirming = true }.disabled(needsIdentity)
            } else {
              Text("预览已过期，请重新输入续期码。").foregroundStyle(Color.rust)
            }
          }
        } else {
          Button("重试原申请") { confirming = true }.disabled(needsIdentity)
        }
      case .points(let order):
        LabeledContent("续期天数", value: "\(order.days) 天")
        LabeledContent("最多扣除", value: "\(order.maxPoints) 积分")
        Button(pending == nil ? "确认积分续期" : "重试原申请") { confirming = true }.disabled(needsIdentity)
      }
    } header: {
      Text(pending == nil ? "核对续期内容" : "原申请")
    } footer: {
      Text(summary(item))
    }
    Section {
      if pending == nil {
        Button("重新选择") { reset() }
      } else {
        Button("已在站点核对，清除本机记录") { forgetting = true }
      }
    }
  }

  private func dateRow(_ title: String, _ value: Date) -> some View {
    LabeledContent(title, value: value.formatted(date: .abbreviated, time: .shortened))
  }

  private func summary(_ item: RenewalSubmission) -> String {
    switch item.kind {
    case .voucher(let offer):
      let text = offer.days.map { "延长 \($0) 天" } ?? "转为长期会员"
      return "\(text)，使用 1 次续期码，不扣积分。"
    case .points(let order):
      return "延长 \(order.days) 天，最多扣除 \(order.maxPoints) 积分。"
    }
  }

  private func reset() {
    raw = ""
    suffix = ""
    wallet = nil
    quote = nil
    problem = nil
  }

  private func access() throws -> MembershipAccess {
    try MembershipAccess(site: site, username: name, api: api)
  }

  private func readPending(showEmpty: Bool) {
    do {
      pending = try access().pending()
      if showEmpty { problem = pending == nil ? "这台 iPhone 上没有此账号待确认的申请。" : nil }
    } catch { problem = ReaderError.message(error) }
  }

  private func forgetPending() {
    guard let pending else { return }
    do {
      try access().clear(pending)
      self.pending = nil
      reset()
    } catch { problem = ReaderError.message(error) }
  }

  private func submit(_ action: Action, proof: VerificationProof? = nil) async {
    guard !busy, !needsIdentity else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      let client = try access()
      switch action {
      case .preview:
        let code = try RenewalCode(raw)
        quote = try await client.preview(code, password: password, proof: proof)
        suffix = code.ending
        raw = ""
      case .wallet:
        let previous = try client.pending()
        wallet = try await client.wallet(password: password, proof: proof)
        pending = try client.pending()
        if let previous, case .points = previous.kind, pending == nil {
          finish("站点积分流水已确认上次续期。")
        }
      case .confirm(let approved):
        guard approved == order else { return }
        let receipt = try await client.confirm(approved, password: password, proof: proof)
        var note = receipt.expires.map { "已续期至 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "会员已长期有效"
        if let spent = receipt.spent, let left = receipt.balance { note += "，使用 \(spent) 积分，剩余 \(left) 积分" }
        finish(note + "。")
      }
    } catch {
      let failure = error as? ReaderError
      if proof == nil, api == nil, failure?.code == "GEETEST_REQUIRED" || failure?.code == "GEETEST_CHANGED" {
        do {
          guard let config = try await site.rules().geetest, config.scenes.login != nil else {
            throw ReaderError.explanation("验证规则已变化，请重新连接站点。")
          }
          verifying = action
          challenge = try await LoginChallenge(site: site, rules: config)
        } catch { problem = ReaderError.message(error) }
        return
      }
      readPending(showEmpty: false)
      if case .server(404, _, _) = failure {
        problem = "此站点暂不支持这项续期方式，请联系管理员。"
      } else if case .confirm = action, pending != nil, failure?.canRetry == true || failure == .invalidResponse {
        problem = "还未确认是否续期成功，请核对原申请。"
      } else {
        problem = ReaderError.message(error)
      }
      if failure?.code?.hasPrefix("RENEWAL_") == true || failure?.code == "MEMBERSHIP_PERMANENT"
        || failure?.code == "POINTS_PRICE_CHANGED" || failure?.code == "INSUFFICIENT_POINTS"
      {
        quote = nil
        wallet = nil
      }
    }
  }

  private func finish(_ note: String) {
    password = ""
    raw = ""
    completed(name, note)
    dismiss()
  }
}
