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

struct ChangelogScreen: View {
  @State private var entries: [ReleaseChanges]?

  var body: some View {
    List {
      if let entries {
        if entries.isEmpty {
          Text("本机更新日志暂不可用，可以在 GitHub 查看。").foregroundStyle(Color.muted)
        }
        ForEach(entries) { entry in
          Section {
            ForEach(entry.groups.indices, id: \.self) { index in
              group(entry.groups[index])
            }
            if let page = entry.page {
              Link("查看 \(entry.id) 发布页", destination: page).font(.subheadline)
            }
          } header: {
            HStack {
              Text("Audnext \(entry.id)").font(.headline)
              if entry.id == AppVersion.installed { Text("当前版本").font(.caption).foregroundStyle(Color.forest) }
            }.textCase(nil)
          }
        }
      } else {
        ProgressView("正在读取更新日志")
      }
      if let url = URL(string: "https://github.com/\(PublishedUpdate.repo)/releases") {
        Link("在 GitHub 查看所有版本", destination: url)
      }
    }
    .scrollContentBackground(.hidden).readerPage("更新日志")
    .task {
      guard entries == nil else { return }
      let file = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
      entries = await Self.read(file)
    }
  }

  nonisolated private static func read(_ file: URL?) async -> [ReleaseChanges] {
    guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
    return ReleaseChanges.catalog(text)
  }

  private func group(_ section: ReleaseChanges.Group) -> some View {
    VStack(alignment: .leading, spacing: 11) {
      if let title = section.title { Text(title).font(.headline) }
      ForEach(section.entries.indices, id: \.self) { row in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text("•").font(.body.bold()).foregroundStyle(Color.forest).accessibilityHidden(true)
          Text(section.entries[row]).font(.subheadline).lineSpacing(3).textSelection(.enabled)
        }
      }
    }.padding(.vertical, 6)
  }
}
