import SwiftUI
import UniformTypeIdentifiers

private struct RecordDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data
  init(_ data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct RecordExportScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var status: RecordExport?
  @State private var busy: String?
  @State private var problem: String?
  @State private var saved: ReaderID?
  @State private var confirm = false
  @State private var document: RecordDocument?
  @State private var choosing = false
  @State private var summary = ""
  @State private var nextAction: Action? = .refresh
  private enum Action: Equatable {
    case refresh, request
    case next(RecordExport)
    case save(RecordExport)
  }

  private var disabled: Bool { !reader.online || busy != nil || choosing || nextAction != nil }

  var body: some View {
    List {
      Section {
        Label(reader.rules.name, systemImage: "server.rack").font(.headline)
        Text("从本站导出当前账号已同步的进度、书签和收听历史。文件可能包含明文笔记，请妥善保管。")
          .font(.subheadline).foregroundStyle(Color.muted)
        NavigationLink("查看同步状态", value: ReaderRoute.conflicts)
      } footer: {
        Text("本机独有的足迹、草稿和音频不会写入导出文件。")
      }
      Section {
        if let status {
          details(status)
        }
        if let busy { ProgressView(busy) }
        if let problem { StatusLine(problem) }
        if !reader.online { StatusLine("请联网后再导出。") }
        Button("刷新状态", systemImage: "arrow.clockwise") { nextAction = .refresh }
          .disabled(disabled)
      } footer: {
        Text("可以离开此页稍后查看。保存时，在系统“文件”中选择存放位置。")
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("导出个人记录")
    .task(id: nextAction) {
      guard let action = nextAction else { return }
      await run(action)
      if nextAction == action { nextAction = nil }
    }
    .confirmationDialog("已保存本卷？", isPresented: $confirm, titleVisibility: .visible) {
      Button("已保存，继续") { if let status { nextAction = .next(status) } }
    } message: {
      Text("站点只保留最近两卷。请先保存本卷，再生成下一卷。")
    }
    .fileExporter(isPresented: $choosing, document: document, contentType: .json, defaultFilename: filename) { result in
      document = nil
      guard reader.active else { return }
      switch result {
      case .success: saved = status?.exportId
      case .failure: problem = "文件未能保存，请检查所选位置和可用空间。"
      }
    }
    .onChange(of: choosing) { if !choosing { document = nil } }
    .onDisappear { if !choosing { document = nil } }
  }

  private var filename: String {
    "Audnext-账号记录-\(ListeningJournal.key(Date()))-\(status?.pageNumber ?? 1)"
  }

  @ViewBuilder
  private func details(_ job: RecordExport) -> some View {
    let page = job.pageNumber ?? 1
    switch job.state {
    case .none:
      Text("目前没有有效的导出。").foregroundStyle(Color.muted)
      Button("申请导出", systemImage: "doc.badge.plus") { nextAction = .request }.disabled(disabled)
    case .queued:
      Label("第 \(page) 卷正在排队", systemImage: "clock")
    case .ready:
      let written = saved == job.exportId
      Label("第 \(page) 卷已就绪", systemImage: "doc.text").font(.headline)
      if let expires = job.expiresAt {
        LabeledContent("有效至", value: expires.formatted(date: .abbreviated, time: .shortened))
      }
      if written { Text(summary).font(.subheadline).foregroundStyle(Color.forest) }
      Button(written ? "再次保存第 \(page) 卷" : "保存第 \(page) 卷", systemImage: "square.and.arrow.down") {
        nextAction = .save(job)
      }.disabled(disabled)
      if job.hasMore == true {
        Button("生成下一卷", systemImage: "chevron.right") {
          if written { nextAction = .next(job) } else { confirm = true }
        }.disabled(disabled)
      } else {
        Text("这是本次导出的最后一卷。").font(.caption).foregroundStyle(Color.muted)
      }
    case .failed:
      StatusLine("记录超过站点的导出限制，请联系管理员。")
    }
  }

  private func run(_ action: Action) async {
    guard reader.active, reader.online, busy == nil, !choosing else { return }
    defer { busy = nil }
    problem = nil
    do {
      let api = reader.api
      var expected: ReaderID?
      switch action {
      case .save(let job):
        busy = "正在读取并核对本卷"
        let volume = try await api.volume(for: job)
        guard !Task.isCancelled, reader.active, volume.owner == api.identity, status == job,
          volume.id == job.exportId
        else { return }
        summary = "已保存第 \(volume.page) 卷 · \(volume.progress) 条进度、\(volume.bookmarks) 枚书签、\(volume.history) 条收听历史"
        document = RecordDocument(volume.data)
        choosing = true
        return
      case .refresh:
        busy = "正在检查导出状态"
      case .request:
        busy = "正在申请导出"
        expected = try await api.queueExport()
      case .next(let job):
        busy = "正在申请下一卷"
        expected = try await api.queueExport(after: job)
      }
      var result = try await api.recordExport()
      if let expected, result.exportId != expected {
        try await Task.sleep(for: .milliseconds(650))
        result = try await api.recordExport()
        guard result.exportId == expected else {
          throw ReaderError.explanation("导出任务已更新，请刷新查看最新一卷。")
        }
      }
      guard !Task.isCancelled, reader.active else { return }
      status = result
      guard result.state == .queued else { return }
      busy = "站点正在准备记录"
      for seconds in [1, 2, 4, 5] {
        try await Task.sleep(for: .seconds(seconds))
        let latest = try await api.recordExport()
        guard !Task.isCancelled, reader.active else { return }
        status = latest
        if latest.state != .queued { break }
      }
    } catch {
      guard !Task.isCancelled, reader.active else { return }
      if (error as? ReaderError)?.removesPreview == true {
        status = nil
        saved = nil
      }
      if case ReaderError.server(404, _, _) = error, action == .refresh {
        problem = "站点暂未提供个人记录导出，请检查站点版本。"
      } else {
        problem = ReaderError.message(error)
      }
    }
  }
}
