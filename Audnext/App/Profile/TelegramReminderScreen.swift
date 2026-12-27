import SwiftUI

struct TelegramReminderScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.scenePhase) private var phase
  @State private var profile: TelegramReminders?
  @State private var problem: String?
  @State private var saving = false
  @State private var loading = false
  @State private var requestID = ReaderID()

  var body: some View {
    List {
      if !reader.online {
        StatusLine("请在联网后管理提醒。")
      } else if let problem {
        StatusLine(problem) { Task { await load() } }
      }
      if let value = profile {
        Section {
          if let name = value.username { LabeledContent("站点机器人", value: "@\(name)") }
          LabeledContent("绑定时间") {
            Text(value.registeredAt, format: .dateTime.year().month().day().hour().minute())
          }
        } footer: {
          Text("提醒由站点机器人私聊发送。修改提醒不会解除绑定，也不会开启自动续期。")
        }
        Section {
          if value.schedule != nil || value.subscribed {
            Toggle("会员到期提醒", isOn: selection(value, value.subscribed, choice: TelegramReminders.Change.expiry))
            if value.supportsSeries, value.subscribed, let series = value.series {
              Toggle("多次提醒", isOn: selection(value, series, choice: TelegramReminders.Change.repeatReminder))
            }
          } else {
            Text("站点暂未开放到期提醒。").foregroundStyle(Color.muted)
          }
        } footer: {
          if let schedule = value.schedule {
            Text(scheduleText(schedule, repeats: value.subscribed && value.series == true))
          } else if value.subscribed {
            Text("到期提醒已暂停，仍可退订。")
          }
        }
        if let enabled = value.announcements, enabled || value.announcementsAvailable == true {
          Section {
            Toggle("Telegram 站点通知", isOn: selection(value, enabled, choice: TelegramReminders.Change.announcement))
          } footer: {
            Text(value.announcementsAvailable == true ? "关闭后仍可收到反馈回复。" : "站点通知已暂停，仍可退订。")
          }
        }
      }
      if saving { ProgressView("正在保存") }
      if loading && profile == nil { ProgressView("正在查询绑定状态") }
    }
    .disabled(saving || loading || !reader.online)
    .scrollContentBackground(.hidden)
    .readerPage("Telegram 提醒")
    .toolbar {
      Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }
        .disabled(saving || loading || !reader.online)
    }
    .task(id: reader.online) { if reader.online { await load() } }
    .onChange(of: phase) { _, phase in if phase == .active { Task { await load() } } }
    .refreshable { await load() }
  }

  private func scheduleText(_ schedule: TelegramReminders.Schedule, repeats: Bool) -> String {
    let window = String(format: "北京时间 %02d:00 至 %02d:00", schedule.hour, schedule.endHour)
    if repeats, let days = schedule.days, !days.isEmpty {
      let dates = days.sorted(by: >).map { $0 == 0 ? "到期后 24 小时内" : "提前 \($0) 天" }.joined(separator: "、")
      return "\(dates)，\(window)提醒。"
    }
    return "到期前 \(schedule.leadDays) 天内，\(window)提醒一次。"
  }

  private func selection(
    _ value: TelegramReminders,
    _ enabled: Bool,
    choice: @escaping (Bool) -> TelegramReminders.Change
  ) -> Binding<Bool> {
    Binding(
      get: { enabled },
      set: { newValue in
        guard enabled != newValue else { return }
        let change = choice(newValue)
        Task { await save(value, change: change) }
      }
    )
  }

  private func load() async {
    guard reader.active, reader.online, !saving else { return }
    let id = ReaderID()
    requestID = id
    loading = true
    defer { if id == requestID { loading = false } }
    do {
      let next = try await reader.api.telegramReminders()
      guard reader.active, id == requestID, !Task.isCancelled else { return }
      profile = next
      problem = nil
    } catch {
      guard reader.active, id == requestID, !Task.isCancelled else { return }
      profile = nil
      if let error = error as? ReaderError, case .server(403...404, _, _) = error {
        problem = "当前账号没有可管理的 Telegram 绑定，请在站点确认绑定与通知设置。"
      } else {
        problem = ReaderError.message(error)
      }
    }
  }

  private func save(_ original: TelegramReminders, change: TelegramReminders.Change) async {
    guard reader.active, reader.online, !saving, !loading, profile?.revision == original.revision else { return }
    saving = true
    problem = nil
    defer { saving = false }
    do {
      let updated = try await reader.api.updateTelegram(original, change: change)
      guard reader.active else { return }
      profile = updated
      reader.message = "Telegram 提醒已更新。"
    } catch {
      // A failed response can still mean the server applied the change.
      // Re-read before another write, never retry a switch automatically.
      profile = nil
      problem = ReaderError.message(error)
    }
  }
}
