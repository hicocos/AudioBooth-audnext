import SwiftUI
import UniformTypeIdentifiers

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
          if updates.checking { ProgressView() }
        }
      }.disabled(updates.checking)
      Button("从文档站检查更新") {
        Task { await updates.check(manual: true, source: .documentation) }
      }.disabled(updates.checking)
      if let status = updates.status {
        Text(status).font(.subheadline).foregroundStyle(Color.muted)
      }
      Toggle("启动时检查更新", isOn: $updates.automatic)
    } header: {
      Text("版本更新")
    } footer: {
      Text("默认从 GitHub 查询 iPhone 正式版，也可以手动选择文档站。自动检查只访问 GitHub，每 6 小时最多一次。选择稍后提醒会将这个版本的提示推迟 24 小时。查询不会附带书库地址或账号凭据。")
    }
  }
}

private struct IPADocument: FileDocument {
  static var fileType: UTType { UTType(filenameExtension: "ipa", conformingTo: .data) ?? .data }
  static var readableContentTypes: [UTType] { [fileType] }
  let data: Data
  init(_ data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct UpdateScreen: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let update: PublishedUpdate
  @State private var transfer: Task<Void, Never>?
  @State private var document: IPADocument?
  @State private var choosing = false
  @State private var problem: String?
  @State private var saved = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          HStack(spacing: 15) {
            Image("CloudMark").resizable().scaledToFit().frame(width: 65)
            VStack(alignment: .leading, spacing: 6) {
              Text("Audnext \(update.displayVersion)").font(.title2.bold())
              Text(ByteCountFormatter.string(fromByteCount: update.size, countStyle: .file) + " · iPhone · 未签名").font(
                .subheadline
              ).foregroundStyle(Color.muted)
            }
          }
          Text("下载后请使用自己的 Apple ID 签名安装。升级前先同步，沿用原开发团队和应用标识覆盖安装。请保留旧版，不要提前卸载。")
            .font(.subheadline).readerCard()
          if !update.notes.isEmpty {
            Text(update.notes).font(.body).textSelection(.enabled).lineSpacing(4)
          }
          if let hash = update.checksum {
            VStack(alignment: .leading, spacing: 6) {
              Text(update.source.rawValue + " 提供的 SHA-256").font(.caption.bold())
              Text(hash).font(.caption.monospaced()).textSelection(.enabled)
            }.foregroundStyle(Color.muted)
          }
          if update.canVerify {
            Text("选择校验并保存时，应用将从 docs.audnext.com 下载此版本，核对文件大小和 SHA-256 后再打开“文件”。")
              .font(.footnote).foregroundStyle(Color.muted)
            Link("直接从 GitHub 下载 IPA", destination: update.ipa)
          }
          Link("在 GitHub 查看此版本", destination: update.page)
          if let help = URL(string: "https://docs.audnext.com/docs/reader/ios/") {
            Link("安装与覆盖升级指南", destination: help)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }.readerPage("发现新版本")
        .safeAreaInset(edge: .bottom) { actions }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }
    .fileExporter(
      isPresented: $choosing,
      document: document,
      contentType: IPADocument.fileType,
      defaultFilename: update.filename
    ) { result in
      document = nil
      switch result {
      case .success: saved = true
      case .failure: problem = "未能保存安装包，请检查保存位置和可用空间。"
      }
    }
    .onChange(of: choosing) { if !choosing { document = nil } }
    .onDisappear { if !choosing { transfer?.cancel() } }
  }

  private var actions: some View {
    VStack(spacing: 10) {
      if let problem {
        Text(problem).font(.footnote).foregroundStyle(Color.rust)
      } else if saved {
        Label("校验通过，安装包已保存。", systemImage: "checkmark.circle").font(.subheadline)
      }
      if let transfer {
        ProgressView("正在下载并核对安装包…")
        Button("取消下载", role: .cancel) { transfer.cancel() }.frame(minHeight: 44)
      } else {
        if update.canVerify {
          Button("校验并保存 IPA", systemImage: "arrow.down.doc", action: download)
            .buttonStyle(PrimaryButtonStyle()).disabled(choosing)
        } else {
          Link(destination: update.ipa) { Label("下载 IPA", systemImage: "arrow.down.circle") }
            .buttonStyle(PrimaryButtonStyle())
        }
        Button("稍后提醒") {
          model.updates.later(update); dismiss()
        }.frame(minHeight: 36)
      }
    }.padding().background(.bar)
  }

  private func download() {
    guard transfer == nil, !choosing else { return }
    problem = nil
    saved = false
    transfer = Task {
      defer { transfer = nil }
      do {
        let bytes = try await update.verifiedPackage()
        try Task.checkCancellation()
        document = IPADocument(bytes)
        choosing = true
      } catch {
        if !Task.isCancelled { problem = ReaderError.message(error) }
      }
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
