import SwiftUI

struct UpdateSection: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var updates = model.updates
    Section {
      NavigationLink("更新日志") { ChangelogScreen() }
      Button {
        Task { await updates.check(manual: true) }
      } label: {
        HStack {
          Text("检查更新")
          Spacer()
          if updates.checking {
            ProgressView()
          } else if let status = updates.status {
            Text(status).font(.caption).foregroundStyle(Color.muted)
          }
        }
      }.disabled(updates.checking)
      Toggle("启动时检查更新", isOn: $updates.automatic)
    } header: {
      Text("版本更新")
    } footer: {
      Text("从 GitHub 查询 iPhone 正式版。自动检查每 6 小时最多一次，选择稍后会将这个版本的提醒推迟 24 小时。查询不会附带站点地址或账号凭据。")
    }
  }
}

struct UpdateScreen: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let update: PublishedUpdate

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          HStack(spacing: 15) {
            Image("CloudMark").resizable().scaledToFit().frame(width: 65)
            VStack(alignment: .leading, spacing: 6) {
              Text("Audnext \(update.id)").font(.title2.bold())
              Text(ByteCountFormatter.string(fromByteCount: update.size, countStyle: .file) + " · iPhone · 未签名").font(
                .subheadline
              ).foregroundStyle(Color.muted)
            }
          }
          Text("下载 IPA 后，请用自己的 Apple 签名安装。升级时沿用原签名和应用标识，以保留本机数据。")
            .font(.subheadline).readerCard()
          if !update.notes.isEmpty {
            Text(update.notes).font(.body).textSelection(.enabled).lineSpacing(4)
          }
          if let hash = update.checksum {
            VStack(alignment: .leading, spacing: 6) {
              Text("GitHub 提供的 SHA-256").font(.caption.bold())
              Text(hash).font(.caption.monospaced()).textSelection(.enabled)
            }.foregroundStyle(Color.muted)
          }
          Link("在 GitHub 查看此版本", destination: update.page)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }.readerPage("发现新版本")
        .safeAreaInset(edge: .bottom) {
          VStack(spacing: 12) {
            Link(destination: update.ipa) { Label("下载 IPA", systemImage: "arrow.down.circle") }
              .buttonStyle(PrimaryButtonStyle())
            Button("稍后提醒") {
              model.updates.later(update); dismiss()
            }.frame(minHeight: 36)
          }.padding().background(.bar)
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }
  }
}

private struct ChangelogScreen: View {
  var body: some View {
    List {
      release(
        "0.0.2",
        [
          "首页优先显示同一账号和书库的近期馆藏。支持松绿与海蓝配色、四个自定义入口、站点公告和消息提醒。",
          "找书支持按书名、最近入库或搜索相关度排序。书目、作者、演播者每页 24 项。发现页可以单独切换顶部推荐。",
          "支持切换和移除服务器与账号。绑定 Telegram 时再输入绑定码。可信局域网可在确认风险后连接私有 HTTP 地址。",
          "新增收听足迹日历和本机书签索引。支持按专辑分组选集、收藏单集连播，离线查看有效下载组成的书单。",
          "专辑页支持滑动切换目录、书签和相关作品，保留各自的浏览位置。简介默认展开，点按长简介可收起。",
          "修正目录播放标记、简介换行和片头片尾，支持离线修改跳过设置。新增定时播完本章、应用混音和系统单集收藏。",
          "新增头像裁剪、读者注册和邮箱验证。支持直放和本机文件的 13 种音效，快节奏可加速长静音。",
          "播放器支持片段复听、切换音源和导入本机字幕。可定位到刚才 30 秒，或自选起止点和次数。",
          "同一段可定位的音频内拖动进度时减少重复请求。按选集顺序前后切换，换书单时清除旧的预读。",
          "支持手动或定期检查 GitHub 上的 iOS 正式版，更新日志可离线查看。",
        ]
      )
      release(
        "0.0.1",
        [
          "首次提供原生 iPhone 播放器。支持站点登录、书库、收藏和书单。",
          "支持原音播放、服务器转码、断点续听、授权下载、书签和跨设备进度同步。",
        ]
      )
    }.scrollContentBackground(.hidden).readerPage("更新日志")
  }

  private func release(_ version: String, _ notes: [String]) -> some View {
    Section {
      ForEach(notes, id: \.self) { note in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Circle().fill(Color.forest).frame(width: 5, height: 5).offset(y: -3)
          Text(note).font(.subheadline).lineSpacing(3)
        }
      }
    } header: {
      HStack {
        Text("Audnext \(version)").font(.headline)
        if version == AppVersion.installed { Text("当前版本").font(.caption).foregroundStyle(Color.forest) }
      }.textCase(nil)
    }
  }
}
