import SwiftUI

struct ProfileScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(AppModel.self) private var model
  @State private var signingOut = false
  @State private var editingAvatar = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack {
          Text("我的").font(.largeTitle.bold()).foregroundStyle(Color.ink)
          Spacer()
          NavigationLink(value: ReaderRoute.preferences) {
            Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
          }.accessibilityLabel("播放与外观设置")
        }
        profile
        DailyListeningCard()
        VStack(spacing: 0) {
          row("本机下载", icon: "arrow.down.circle", route: .downloads, value: "\(reader.downloads.books.count) 本")
          Divider()
          row("收听历史", icon: "clock.arrow.circlepath", route: .localHistory)
          Divider()
          row("我的书签", icon: "bookmark", route: .marks)
          Divider()
          row("进度同步", icon: "arrow.triangle.2.circlepath", route: .conflicts, value: syncLabel)
          Divider()
          if reader.online {
            row("收听统计", icon: "chart.bar", route: .listening)
            Divider()
            row(
              "消息中心",
              icon: "bell",
              route: .notifications,
              value: reader.unread == 0 ? (reader.hasNewAnnouncement ? "新公告" : "") : "\(reader.unread) 条未读"
            )
            Divider()
            row("我的反馈", icon: "text.bubble", route: .feedback)
          } else {
            Button("重新连接站点") { Task { await reader.resumeNetwork() } }
              .frame(maxWidth: .infinity, minHeight: 52)
          }
        }.readerCard(inset: 14)
        VStack(spacing: 0) {
          row("服务器与账号", icon: "server.rack", route: .accounts)
          Divider()
          row("连接检查", icon: "network", route: .diagnostics(reader.player.current?.itemId))
          Divider()
          if reader.online {
            if reader.library.account?.administrator == false {
              row("邮箱与提醒", icon: "envelope", route: .email)
              Divider()
            }
            row("导出个人记录", icon: "square.and.arrow.down", route: .exportRecords)
            Divider()
            row("设备管理", icon: "desktopcomputer", route: .devices)
            Divider()
          }
          row("播放与外观", icon: "slider.horizontal.3", route: .preferences)
          Divider()
          row("关于 Audnext", icon: "info.circle", route: .about)
        }.readerCard(inset: 14)
        Button("退出登录", role: .destructive) { signingOut = true }
          .font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 50)
          .background(Color.card, in: RoundedRectangle(cornerRadius: 15))
      }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 26)
    }
    .background { ReaderBackdrop() }
    .toolbar(.hidden, for: .navigationBar)
    .refreshable { await reader.refresh() }
    .task { if reader.online { await reader.refreshUnread() } }
    .sheet(isPresented: $editingAvatar) { AvatarEditor() }
    .confirmationDialog("退出当前账号？", isPresented: $signingOut, titleVisibility: .visible) {
      Button("退出登录", role: .destructive) { Task { await model.signOut() } }
    } message: {
      if reader.progress.unsaved.isEmpty {
        Text("播放会停止。未确认的收听记录将保存在本机，下次使用同一账号和设备登录后继续同步。")
      } else {
        Text("设备无法写入部分收听记录。现在退出会丢失内存中尚未保存的进度，建议先释放空间。")
      }
    }
  }

  private var profile: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack(spacing: 16) {
        Button {
          editingAvatar = true
        } label: {
          ReaderAvatar(size: 59)
            .overlay(alignment: .bottomTrailing) {
              if reader.online {
                Image(systemName: "camera.fill").font(.caption2).padding(5).background(Color.card, in: Circle())
              }
            }
        }.buttonStyle(.plain).accessibilityLabel("更换头像").disabled(!reader.online || reader.library.account == nil)
        VStack(alignment: .leading, spacing: 5) {
          Text(reader.library.account?.username ?? "读者").font(.title2.bold()).foregroundStyle(Color.ink)
          Text(reader.rules.name).font(.subheadline.weight(.medium)).foregroundStyle(Color.forest)
          if reader.site.origin.isLocalHTTP {
            Text("局域网 · 未加密").font(.caption.weight(.semibold)).foregroundStyle(Color.rust)
          }
          Text(reader.site.origin.value).font(.caption).foregroundStyle(Color.muted).textSelection(.enabled)
        }
        Spacer()
      }
      if let limits = reader.library.account?.limits {
        Divider()
        HStack {
          Label("设备上限 \(limits.deviceLimit)", systemImage: "iphone")
          Spacer()
          Label("播放名额 \(limits.playbackLimit)", systemImage: "headphones")
        }.font(.subheadline).foregroundStyle(Color.muted)
      }
    }
    .padding(20).background(Color.mist, in: RoundedRectangle(cornerRadius: 23))
  }

  private var syncLabel: String {
    if !reader.progress.unsaved.isEmpty { return "本机写入失败" }
    if reader.progress.damaged || reader.bookmarks.damaged || reader.skips.damaged { return "有记录需检查" }
    if reader.progress.conflicts > 0 { return "\(reader.progress.conflicts) 项冲突" }
    if reader.progress.syncing { return "正在同步" }
    let count =
      reader.progress.pending + reader.progress.pendingFinishes + reader.bookmarks.pending.count + reader.skips.pending
    if count > 0 { return "\(count) 条待同步" }
    return "已同步"
  }

  private func row(_ title: String, icon: String, route: ReaderRoute, value: String = "") -> some View {
    NavigationLink(value: route) {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(Color.forest).frame(width: 29)
        Text(title).font(.body.weight(.medium)).foregroundStyle(Color.ink)
        Spacer()
        if !value.isEmpty { Text(value).font(.caption).foregroundStyle(Color.muted) }
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
      }
      .frame(minHeight: 52).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
