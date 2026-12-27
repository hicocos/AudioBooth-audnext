import SwiftUI

struct DownloadsScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var removing: OfflineBook?
  @State private var search = ""
  @State private var problem: String?
  @State private var refreshing = false
  @State private var clearing: [ReaderID]?

  private var downloads: Downloads { reader.downloads }
  private var expired: [OfflineBook] {
    downloads.ordered.filter {
      $0.status == .ready && $0.expires <= Date() && $0.id != downloads.active && !downloads.busy.contains($0.id)
    }
  }

  private var books: [OfflineBook] {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if term.isEmpty { return downloads.ordered }
    return downloads.ordered.filter {
      [$0.book.title, $0.book.author, $0.book.narrator].contains { $0.localizedCaseInsensitiveContains(term) }
    }
  }

  var body: some View {
    List {
      if !reader.online {
        Section {
          StatusLine("当前离线，可播放许可有效的本机副本。") { Task { await reader.resumeNetwork() } }
          NavigationLink("离线书单", value: ReaderRoute.lists)
        }
      }
      if downloads.needsWiFi && reader.online {
        Label("已设置仅在 Wi-Fi 下下载，连接后自动继续。", systemImage: "wifi")
          .font(.subheadline).foregroundStyle(Color.muted)
      }
      if downloads.damaged { StatusLine("部分下载记录无法读写，已保留原文件。") }
      if !expired.isEmpty {
        Section {
          HStack {
            VStack(alignment: .leading, spacing: 6) {
              Text("许可已过期 · \(expired.count) 本").font(.subheadline.bold())
              Text("本机占用 " + bytes(expired.reduce(0) { $0 + $1.downloaded }))
                .font(.caption).foregroundStyle(Color.muted)
            }
            Spacer()
            if reader.online {
              Button("更新许可") {
                let ids = expired.map(\.id)
                Task { await checkAll(only: Set(ids)) }
              }.disabled(refreshing)
            }
            Button("清理", role: .destructive) { clearing = expired.map(\.id) }.disabled(refreshing)
          }
          .buttonStyle(.borderless)
          .font(.subheadline.weight(.medium))
        }
      }
      if let problem { StatusLine(problem) }
      if downloads.books.isEmpty {
        ContentUnavailableView(
          "没有本机下载",
          systemImage: "arrow.down.circle",
          description: Text("在有下载权限的专辑详情中，选择“下载整本”即可保存到这台 iPhone。")
        )
        .listRowBackground(Color.clear)
      } else {
        Section {
          ForEach(books) { copy in
            DownloadRow(copy: copy) { removing = copy }
              .swipeActions {
                Button("移除", role: .destructive) { removing = copy }
              }
          }
        } header: {
          HStack {
            Text("共 \(downloads.books.count) 本")
            Spacer()
            Text(bytes(downloads.books.values.reduce(0) { $0 + $1.downloaded }))
          }
        } footer: {
          Text("下载在前台进行，返回应用后会从断点继续。每次联网播放会检查站点授权。移除副本不会删除未同步的收听记录。")
        }
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("本机下载")
    .searchable(text: $search, prompt: "搜索本机书目")
    .refreshable { await reader.refresh() }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("继续未完成的下载", systemImage: "arrow.down") {
            for item in downloads.ordered where item.status == .incomplete { downloads.resume(item.id) }
          }.disabled(!reader.online || !downloads.allowed)
          Button("全部暂停", systemImage: "pause") {
            for item in downloads.ordered { downloads.pause(item.id) }
          }
          Button("检查离线许可", systemImage: "checkmark.shield") {
            Task { await checkAll() }
          }.disabled(!reader.online || refreshing)
        } label: {
          if refreshing { ProgressView() } else { Image(systemName: "ellipsis.circle") }
        }.accessibilityLabel("管理下载")
      }
    }
    .confirmationDialog(
      "移除本机副本？",
      isPresented: Binding(
        get: { removing != nil },
        set: { if !$0 { removing = nil } }
      ),
      titleVisibility: .visible,
      presenting: removing
    ) { copy in
      Button("移除", role: .destructive) {
        Task {
          await remove(copy.id)
        }
      }
    } message: { copy in
      Text("将删除《\(copy.book.title)》的本机音频。站点上的书目和收藏会保留。")
    }
    .confirmationDialog(
      "清理许可过期的音频？",
      isPresented: Binding(
        get: { clearing != nil },
        set: { if !$0 { clearing = nil } }
      ),
      titleVisibility: .visible,
      presenting: clearing
    ) { ids in
      Button("移除 \(ids.count) 本过期副本", role: .destructive) {
        Task {
          for id in ids {
            guard !Task.isCancelled else { return }
            if let copy = downloads.books[id], copy.status == .ready, copy.expires <= Date() {
              await remove(id)
            }
          }
        }
      }
    } message: { _ in
      Text("过期副本可以联网重新检查许可。清理后需重新下载音频，待同步的收听记录和书签草稿仍会保留。")
    }
  }

  private func remove(_ id: ReaderID) async {
    if reader.player.current?.download == id { reader.player.stop() }
    do {
      try await downloads.remove(id)
      guard downloads.books[id] == nil else { return }
      reader.player.removeDownloadedEntries(id)
    } catch { problem = ReaderError.message(error) }
  }

  private func checkAll(only ids: Set<ReaderID>? = nil) async {
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    problem = nil
    for copy in downloads.ordered where copy.status != .incomplete && ids?.contains(copy.id) != false {
      guard !Task.isCancelled else { return }
      do { try await downloads.renew(copy.id, reserve: false) } catch { problem = ReaderError.message(error) }
    }
  }
}

private struct DownloadRow: View {
  @Environment(ReaderContext.self) private var reader
  let copy: OfflineBook
  let remove: @MainActor () -> Void

  private var downloads: Downloads { reader.downloads }
  private var active: Bool { downloads.active == copy.id || downloads.waiting.contains(copy.id) }
  private var playable: Bool { copy.valid && downloads.allowed }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        BookArtwork(cover: copy.book.cover, title: copy.book.title, size: 240, radius: 10).frame(width: 60, height: 73)
        VStack(alignment: .leading, spacing: 6) {
          Text(copy.book.title).font(.headline).foregroundStyle(Color.ink).lineLimit(2)
          Text(downloads.state(copy)).font(.caption.bold()).foregroundStyle(playable ? Color.forest : Color.muted)
          Text("\(bytes(copy.downloaded)) / \(bytes(copy.total))").font(.caption.monospacedDigit()).foregroundStyle(
            Color.muted
          )
        }
        Spacer(minLength: 0)
        action
      }
      if !playable || active { ProgressView(value: copy.fraction) }
      if copy.status == .ready {
        Text("许可至 \(copy.expires.formatted(date: .abbreviated, time: .shortened))")
          .font(.caption).foregroundStyle(copy.valid ? Color.muted : Color.rust)
        if let local = downloads.positions[copy.id] {
          Text("本机位置 \(ListeningTime.clock(local.position.bookMs))\(local.localOnly ? " · 仅本机" : "")")
            .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
        }
      }
      if let issue = downloads.problems[copy.id] {
        Text(issue).font(.caption).foregroundStyle(Color.rust)
      }
      HStack {
        if playable { NavigationLink("专辑详情", value: ReaderRoute.book(copy.book.id, version: copy.id)) }
        if reader.online && copy.status != .incomplete {
          Button("更新许可与同步") { renew() }.disabled(downloads.busy.contains(copy.id) || active)
        }
        Spacer()
        Button("移除", role: .destructive) { remove() }.disabled(downloads.busy.contains(copy.id))
      }
      .font(.subheadline.weight(.medium))
      .buttonStyle(.borderless)
    }
    .padding(.vertical, 9)
  }

  @ViewBuilder
  private var action: some View {
    if active {
      SymbolButton("暂停下载", "pause.circle") { downloads.pause(copy.id) }.buttonStyle(.borderless)
    } else if downloads.busy.contains(copy.id) {
      ProgressView().frame(width: 44)
    } else if playable {
      SymbolButton("播放本机副本", "play.fill") {
        reader.play(PlayRequest(copy.book.id, title: copy.book.title, download: copy.id))
      }
      .buttonStyle(.borderless).background(Color.foam, in: Circle())
    } else if copy.status == .incomplete || copy.status == .damaged {
      SymbolButton("继续下载", "arrow.down.circle") { downloads.resume(copy.id) }
        .disabled(!reader.online || !downloads.allowed).buttonStyle(.borderless)
    } else {
      Image(systemName: "lock").foregroundStyle(Color.muted).frame(width: 44)
    }
  }

  private func renew() {
    Task {
      do {
        try await downloads.renew(copy.id)
        reader.message = "离线许可已更新。"
      } catch { reader.message = ReaderError.message(error) }
    }
  }
}

private func bytes(_ count: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}
