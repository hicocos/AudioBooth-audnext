import SwiftUI

struct MembershipScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var wallet: MembershipWallet?
  @State private var busy = false
  @State private var renewing = false
  @State private var problem: String?
  @State private var quote: MembershipOrder?
  @State private var pending: MembershipOrder?
  @State private var challenge: LoginChallenge?
  private var orders: MembershipOrders { .init(files: reader.downloads.files) }

  var body: some View {
    List {
      if busy { ProgressView("正在联系站点") }
      if let problem { StatusLine(problem) }
      if let wallet {
        overview(wallet)
        if let pending {
          Section {
            Text("上次申请续期 \(pending.days) 天，尚未收到确认。请刷新查看积分记录，或核对后重试原申请。")
            Button("核对并重试原申请") { quote = pending }
          }
        }
        if wallet.enabled, let progress = wallet.progress { rewards(wallet, progress) }
        if wallet.membershipStatus != .permanent && pending == nil {
          Section {
            Button("兑换续期码", systemImage: "ticket") { renewing = true }
          }
          if wallet.price(days: 1) != nil {
            MembershipOffers(wallet: wallet) { order in quote = order }
          }
        }
        if !wallet.items.isEmpty {
          Section("近期积分记录") {
            ForEach(wallet.items) { row in
              HStack {
                VStack(alignment: .leading, spacing: 5) {
                  Text(row.label).font(.subheadline.bold())
                  if let reason = row.reason { Text(reason).font(.caption) }
                  Text(row.createdAt, format: .dateTime.year().month().day().hour().minute()).font(.caption)
                    .foregroundStyle(Color.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                  Text(row.delta > 0 ? "+\(row.delta)" : "\(row.delta)").font(.headline).foregroundStyle(Color.forest)
                  Text("余额 \(row.balanceAfter)").font(.caption).foregroundStyle(Color.muted)
                }.monospacedDigit()
              }.padding(.vertical, 3)
            }
          }
        }
      }
      if !reader.online { StatusLine("联网后可查看最新余额和会员期限。") }
    }
    .scrollContentBackground(.hidden)
    .readerPage("积分与会员")
    .toolbar {
      Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(!reader.online || busy)
    }
    .task(id: reader.online) { if reader.online { await load() } }
    .refreshable { await load() }
    .disabled(busy || !reader.online)
    .confirmationDialog(
      "确认使用积分续期？",
      isPresented: Binding(get: { quote != nil }, set: { if !$0 { quote = nil } }),
      titleVisibility: .visible,
      presenting: quote
    ) { order in
      Button("确认续期 \(order.days) 天") { Task { await renew(order) } }
    } message: { order in
      Text("将从「\(reader.library.account?.username ?? "当前账号")」扣除最多 \(order.maxPoints) 积分，延长 \(order.days) 天会员有效期。")
    }
    .sheet(isPresented: $renewing) {
      RenewalScreen(site: reader.site, username: reader.library.account?.username ?? "当前读者", api: reader.api) {
        _,
        note in
        reader.message = note
        Task { await load() }
      }
    }
    .sheet(item: $challenge) { value in
      VerificationSheet(challenge: value) { result in
        switch result {
        case .success(let proof): Task { await claim(.checkin, proof: proof) }
        case .failure(let error): problem = ReaderError.message(error)
        }
      }
    }
  }

  private func overview(_ value: MembershipWallet) -> some View {
    Section {
      VStack(alignment: .leading, spacing: 8) {
        Text("可用积分").font(.subheadline).foregroundStyle(Color.muted)
        Text(value.balance.formatted()).font(.largeTitle.bold()).foregroundStyle(Color.forest)
        Text(value.membershipStatus.label).font(.headline)
        if let expires = value.membershipExpiresAt {
          Text("会员有效至 " + expires.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
        }
        if value.membershipStatus == .grace, let end = value.graceEndsAt {
          Text("宽限期至 " + end.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
        }
        if !value.enabled { Text("当前站点暂未开放积分服务。").font(.subheadline).foregroundStyle(Color.muted) }
      }.padding(.vertical, 6)
    }
  }

  private func rewards(_ value: MembershipWallet, _ progress: MembershipWallet.Progress) -> some View {
    Section {
      if value.rewards.checkinPoints > 0 {
        LabeledContent("连续签到", value: "\(progress.streak) 天")
        Button(progress.checkedIn ? "今日已签到" : "每日签到 · +\(value.rewards.checkinPoints)") {
          Task { await claim(.checkin) }
        }.disabled(!value.eligible(.checkin))
      }
      if value.rewards.listenPoints > 0 {
        VStack(alignment: .leading, spacing: 9) {
          Text("今天已听 \(ListeningTime.clock(progress.listenedMs)) · 目标 \(value.rewards.listenMinutes) 分钟")
            .font(.subheadline.monospacedDigit())
          ProgressView(
            value: ListeningTime.fraction(progress.listenedMs, of: Int64(value.rewards.listenMinutes) * 60_000)
          )
          Text("本周已领取 \(progress.week.count) 天").font(.caption).foregroundStyle(Color.muted)
        }
        Button(progress.listeningClaimed ? "今日听书积分已领取" : "领取听书积分 · +\(value.rewards.listenPoints)") {
          Task { await claim(.listening) }
        }.disabled(!value.eligible(.listening))
      }
    } header: {
      Text("今日任务 · " + progress.day)
    } footer: {
      Text("按北京时间和已同步的收听时长计算。站点任务与本机每日目标分开统计。")
    }
  }

  private func load() async {
    guard !busy, reader.active, reader.online else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      let value = try await reader.api.wallet()
      guard !Task.isCancelled, reader.active else { return }
      pending = try orders.reconcile(with: value)
      wallet = value
    } catch {
      guard !Task.isCancelled, reader.active else { return }
      wallet = nil
      if case ReaderError.server(404, _, _) = error {
        problem = "站点尚未提供积分服务。"
      } else {
        problem = ReaderError.message(error)
      }
    }
  }

  private func claim(_ task: MembershipWallet.Reward, proof: VerificationProof? = nil) async {
    guard let wallet, !busy, reader.active, reader.online else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      let updated = try await reader.api.claim(task, using: wallet, proof: proof)
      guard reader.active else { return }
      self.wallet = updated
      reader.message = task == .checkin ? "已签到。" : "已领取听书积分。"
    } catch {
      guard reader.active else { return }
      if task == .checkin, proof == nil, (error as? ReaderError)?.code == "GEETEST_REQUIRED" {
        do {
          guard let rules = try await reader.site.rules().geetest, rules.scenes.checkin != nil else {
            throw ReaderError.explanation("站点签到验证规则已更新，请刷新后重试。")
          }
          challenge = try await LoginChallenge(site: reader.site, rules: rules, scene: .checkin)
        } catch { problem = ReaderError.message(error) }
      } else {
        problem = ReaderError.message(error)
      }
    }
  }

  private func renew(_ order: MembershipOrder) async {
    guard !busy, reader.active, reader.online else { return }
    busy = true
    problem = nil
    var warning: String?
    do {
      let receipt = try await orders.submit(order, api: reader.api)
      if reader.active { reader.message = "已续期 \(order.days) 天，使用 \(-receipt.delta) 积分。" }
    } catch { warning = ReaderError.message(error) }
    busy = false
    guard reader.active else { return }
    wallet = nil
    await load()
    if pending != nil {
      problem = "本次续期尚未确认，请核对积分记录。"
    } else if let warning, wallet?.items.contains(where: { $0.matches(order) }) != true {
      problem = warning
    }
  }
}
