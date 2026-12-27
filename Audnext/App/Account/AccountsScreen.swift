import SwiftUI

struct AccountsScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(AppModel.self) private var model
  @State private var adding = false
  @State private var code = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 10) {
          Label(reader.rules.name, systemImage: reader.site.origin.isLocalHTTP ? "lock.open" : "lock.shield")
            .font(.headline)
          Text(reader.site.origin.value).foregroundStyle(Color.muted).font(.footnote).textSelection(.enabled)
          if !reader.site.origin.isLocalHTTP { Button("显示站点二维码", systemImage: "qrcode") { code = true } }
          if reader.site.origin.isLocalHTTP {
            Text("未加密 · 仅在可信的私人网络使用").font(.footnote).foregroundStyle(Color.rust)
            Button(reader.requiresConsent ? "确认并恢复连接" : "暂停局域网连接") {
              if reader.requiresConsent { Task { await reader.resumeNetwork() } } else { reader.network.pause() }
            }.buttonStyle(.bordered)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).readerCard()
        RecentAccounts { entry in await model.switchAccount(to: entry) }
        Button("添加其他站点或账号", systemImage: "plus") { adding = true }
          .buttonStyle(PrimaryButtonStyle())
        Text("切换会停止当前播放。已勾选保持登录的账号可以快速切回，未确认的收听记录和下载会按账号保留。")
          .font(.footnote).foregroundStyle(Color.muted)
        if let problem = model.problem { StatusLine(problem) }
      }.padding(20)
    }
    .readerPage("服务器与账号")
    .onAppear { model.refreshProfiles() }
    .sheet(isPresented: $code) { SiteCode(origin: reader.site.origin) }
    .confirmationDialog("前往登录页添加其他账号？", isPresented: $adding, titleVisibility: .visible) {
      Button("继续") { Task { await model.switchAccount() } }
    }
  }
}

struct RecentAccounts: View {
  @Environment(AppModel.self) private var model
  @State private var removing: ReaderProfile?
  @State private var switching: ReaderProfile?
  let select: @MainActor (ReaderProfile) async -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !model.profiles.isEmpty { Text("最近使用").font(.headline) }
      ForEach(model.profiles) { entry in
        let current = model.reader?.api.identity.deviceKey == entry.id
        HStack(spacing: 8) {
          Button {
            if model.reader == nil { Task { await select(entry) } } else { switching = entry }
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(entry.username.isEmpty ? entry.label : entry.username)
                .lineLimit(1).foregroundStyle(Color.ink).font(.body.weight(.semibold))
              Text(entry.site).font(.footnote).foregroundStyle(Color.muted).lineLimit(2)
              HStack {
                Text(current ? "当前账号" : entry.hasSession ? "切换账号" : "重新登录")
                  .foregroundStyle(Color.forest)
                if entry.localHTTP { Text("未加密").foregroundStyle(Color.rust) }
              }.font(.caption.bold())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading).contentShape(Rectangle())
          }.disabled(current || model.busy)
          SymbolButton("移除本机账号记录", "trash") { removing = entry }
            .foregroundStyle(Color.rust)
        }.readerCard(inset: 14)
      }
    }
    .confirmationDialog(
      "删除这条本机记录？",
      isPresented: Binding(
        get: { removing != nil },
        set: { if !$0 { removing = nil } }
      ),
      titleVisibility: .visible,
      presenting: removing
    ) { entry in
      Button("删除本机记录", role: .destructive) { Task { await model.removeProfile(entry) } }
    } message: { entry in
      Text("将移除 \(entry.username) 在 \(entry.site) 的登录凭据。若为当前账号，会停止播放并退出。服务器账号、本机下载和待同步记录均会保留。")
    }
    .confirmationDialog(
      "切换账号并停止播放？",
      isPresented: Binding(
        get: { switching != nil },
        set: { if !$0 { switching = nil } }
      ),
      titleVisibility: .visible,
      presenting: switching
    ) { entry in
      Button("切换到 \(entry.username)") { Task { await select(entry) } }
    } message: { _ in
      Text(model.reader?.progress.unsaved.isEmpty == false ? "部分进度尚未写入本机，切换可能丢失这些记录。" : "当前账号已保存的进度和下载会保留。")
    }
  }
}
