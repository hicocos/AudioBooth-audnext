import SwiftUI

struct AccountSecurityScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var events = PageStore<SecurityEvent>()
  @State private var editing = false
  @State private var revoking = false
  @State private var busy = false
  @State private var problem: String?

  var body: some View {
    List {
      Section {
        Button("修改密码", systemImage: "lock") { editing = true }
        if reader.library.account?.administrator == false {
          NavigationLink(value: ReaderRoute.email) { Label("邮箱与提醒", systemImage: "envelope") }
          if reader.rules.bot != nil {
            NavigationLink {
              TelegramReminderScreen()
            } label: {
              Label("Telegram 提醒", systemImage: "bell")
            }
          }
        }
        NavigationLink(value: ReaderRoute.exportRecords) { Label("导出个人记录", systemImage: "square.and.arrow.down") }
        NavigationLink(value: ReaderRoute.devices) { Label("管理登录设备", systemImage: "desktopcomputer") }
        Button("退出其他设备", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { revoking = true }
      }.disabled(busy || !reader.online)
      if !reader.online { StatusLine("请在联网后管理账号安全。") }
      if let problem { StatusLine(problem) }
      if busy { ProgressView("正在退出其他设备") }

      Section {
        ForEach(events.items) { event in
          VStack(alignment: .leading, spacing: 5) {
            Text(event.label).font(.body.weight(.medium))
            Text(event.occurredAt, format: .dateTime.year().month().day().hour().minute().second())
              .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
          }.padding(.vertical, 4)
        }
        if reader.online {
          PageFooter(store: events, empty: "没有安全记录") { more in await load(more) }
        }
      } header: {
        HStack {
          Text("安全记录")
          Spacer()
          Button("刷新") { Task { await load(false) } }.disabled(busy || !reader.online || events.loading)
        }
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("账号安全")
    .task(id: reader.online) { if reader.online { await load(false) } }
    .refreshable { if reader.online { await load(false) } }
    .sheet(isPresented: $editing) { PasswordChangeSheet() }
    .confirmationDialog("退出其他设备？", isPresented: $revoking, titleVisibility: .visible) {
      Button("确认退出其他设备", role: .destructive) { Task { await revoke() } }
    } message: {
      Text("保留这台 iPhone 的登录。其他设备将退出账号并停止播放，需要重新登录。")
    }
  }

  private func revoke() async {
    guard reader.active, reader.online, !busy else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      try await reader.api.logoutOtherDevices()
      guard reader.active else { return }
      reader.message = "已退出其他设备。"
      await load(false)
    } catch { problem = ReaderError.message(error) }
  }

  private func load(_ more: Bool) async {
    await events.load(more: more) { cursor in try await reader.api.securityEvents(before: cursor) }
  }
}

private struct PasswordChangeSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var current = ""
  @State private var replacement = ""
  @State private var confirmation = ""
  @State private var confirm = false
  @State private var problem: String?
  @State private var busy = false
  @FocusState private var focus: Field?
  private enum Field { case current, new, confirmation }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(reader.rules.name + " · " + (reader.library.account?.username ?? "当前账号")).font(.headline)
          Text(reader.site.origin.value).font(.footnote).foregroundStyle(Color.muted)
          if reader.site.origin.isLocalHTTP {
            StatusLine("当前为未加密的 HTTP 连接，密码将明文传输。请仅在可信的私人网络操作。")
          }
        }
        Section {
          SecureField("当前密码", text: $current).textContentType(.password).focused($focus, equals: .current)
            .submitLabel(.next).onSubmit { focus = .new }
          SecureField("新密码", text: $replacement).textContentType(.newPassword).focused($focus, equals: .new)
            .submitLabel(.next).onSubmit { focus = .confirmation }
          SecureField("再次输入新密码", text: $confirmation).textContentType(.newPassword)
            .focused($focus, equals: .confirmation).submitLabel(.done).onSubmit { focus = nil }
        } footer: {
          Text("新密码至少 12 个字符。修改成功后，所有设备均需重新登录。")
        }
        .privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
        if let problem { StatusLine(problem) }
        if busy { ProgressView("正在提交") }
      }
      .disabled(busy)
      .navigationTitle("修改密码").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            focus = nil
            do {
              _ = try validated()
              confirm = true
            } catch { problem = ReaderError.message(error) }
          }.disabled(busy || !reader.online || current.isEmpty || replacement.isEmpty || confirmation.isEmpty)
        }
      }
      .confirmationDialog("确认修改密码？", isPresented: $confirm, titleVisibility: .visible) {
        Button("修改并重新登录", role: .destructive) { Task { await change() } }
      } message: {
        Text("这台 iPhone 也会退出，播放将停止。本机下载和待同步记录会保留。")
      }
    }
    .interactiveDismissDisabled(busy)
    .onDisappear {
      current = ""; replacement = ""; confirmation = ""
    }
  }

  private func validated() throws -> PasswordChange {
    try PasswordChange(current: current, new: replacement, confirmation: confirmation)
  }

  private func change() async {
    guard !busy, reader.active, reader.online else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      let form = try validated()
      reader.player.checkpoint()
      if let id = reader.player.syncLease?.branchId { await reader.progress.flush(id, immediate: true) }
      guard reader.progress.unsaved.isEmpty else { throw ReaderError.storage }
      guard reader.active, reader.online else { throw ReaderError.network }
      try await reader.api.changePassword(form)
      current = ""; replacement = ""; confirmation = ""
    } catch { problem = ReaderError.message(error) }
  }
}
