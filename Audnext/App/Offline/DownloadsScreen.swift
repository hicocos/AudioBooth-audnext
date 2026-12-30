import SwiftUI

struct DownloadsScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var removing: OfflineBook?
  @State private var adding: OfflineBook?
  @State private var search = ""
  @State private var problem: String?
  @State private var batch: DownloadBatch.Mode?

  private var downloads: Downloads { reader.downloads }
  @State private var filter: Filter = .all

  private enum Filter: String, CaseIterable {
    case all = "全部"
    case available = "可收听"
    case unfinished = "未完成"
    case issues = "需处理"
  }

  private func matches(_ copy: OfflineBook, term: String) -> Bool {
    guard
      term.isEmpty
        || [copy.book.title, copy.book.author, copy.book.narrator].contains(where: {
          $0.localizedStandardContains(term)
        })
    else { return false }
    switch filter {
    case .all: return true
    case .available: return downloads.allowed && copy.valid
    case .unfinished: return copy.status == .incomplete || copy.status == .damaged
    case .issues: return downloads.problems[copy.id] != nil || copy.needsAttention
    }
  }

  var body: some View {
    let ordered = downloads.ordered(by: reader.settings.downloadSort)
    let queued = Set(downloads.waiting)
    let due = ordered.filter {
      $0.needsCheck() && $0.id != downloads.active && !queued.contains($0.id) && !downloads.busy.contains($0.id)
    }
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let books = ordered.filter { matches($0, term: term) }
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
      if !due.isEmpty {
        Section {
          Button {
            batch = .check
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "clock.badge.exclamationmark").font(.title3)
              VStack(alignment: .leading, spacing: 5) {
                Text("\(due.count) 本许可已过期或即将在 3 天内到期").font(.subheadline.bold())
                Text(reader.online ? "联网复核，无需重新下载音频" : "联网后可复核，仍在有效期内的书可以继续收听")
                  .font(.caption).foregroundStyle(Color.muted)
              }
              Spacer()
              Image(systemName: "chevron.right").font(.caption)
            }
          }
        }
      }
      if let problem { StatusLine(problem) }
      if downloads.books.isEmpty {
        ContentUnavailableView(
          "没有本机下载",
          systemImage: "arrow.down.circle",
          description: Text("在有下载权限的专辑详情中，选择“下载整本”或“选集下载”即可保存到这台 iPhone。")
        )
        .listRowBackground(Color.clear)
      } else {
        Section {
          Picker("下载状态", selection: $filter) {
            ForEach(Filter.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
          }
          .pickerStyle(.segmented)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
        }
        Section {
          if books.isEmpty {
            ContentUnavailableView("没有匹配的下载", systemImage: "magnifyingglass", description: Text("试试其他书名或下载状态。"))
              .listRowBackground(Color.clear)
          }
          ForEach(books) { copy in
            DownloadRow(copy: copy, add: { adding = copy }, remove: { removing = copy })
              .swipeActions(allowsFullSwipe: false) {
                Button("移除", role: .destructive) { removing = copy }
              }
          }
        } header: {
          DownloadActions {
            DownloadTotal(books, active: downloads.active)
            Menu {
              sorting
            } label: {
              Label(reader.settings.downloadSort.label, systemImage: "arrow.up.arrow.down")
                .font(.subheadline.weight(.medium)).frame(minHeight: 36)
            }.accessibilityLabel("下载排序，" + reader.settings.downloadSort.label)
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
          Button("继续下载与修复", systemImage: "arrow.down") {
            downloads.resumeAll()
          }.disabled(!reader.online || !downloads.allowed)
          Button("全部暂停", systemImage: "pause") {
            downloads.pauseAll()
          }.disabled(!downloads.canPauseAll)
          Divider()
          sorting
          Button("复核离线许可", systemImage: "checkmark.shield") { batch = .check }
            .disabled(downloads.books.isEmpty)
          Button("检查本机音频", systemImage: "waveform.badge.magnifyingglass") { batch = .inspect }
            .disabled(downloads.books.isEmpty)
          Button("整理下载空间", systemImage: "internaldrive") { batch = .remove }
            .disabled(downloads.books.isEmpty)
        } label: {
          Image(systemName: "ellipsis.circle")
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
    .sheet(item: $adding) { copy in
      TrackPicker(book: copy.book, timeline: copy.manifest.timeline, downloading: true)
    }
    .sheet(item: $batch) { mode in
      DownloadBatchSheet(mode: mode, reader: reader)
    }
  }

  private var sorting: some View {
    @Bindable var settings = reader.settings
    return Picker("下载排序", selection: $settings.downloadSort) {
      ForEach(DownloadSort.allCases, id: \.self) { sort in Text(sort.label).tag(sort) }
    }
  }

  private func remove(_ id: ReaderID) async {
    if reader.player.current?.download == id {
      reader.player.endPlayback(keepList: reader.player.awaitingFirstPlayback)
    }
    do {
      try await downloads.remove(id)
      guard downloads.books[id] == nil else { return }
      reader.player.removeDownloadedEntries(id)
    } catch { problem = ReaderError.message(error) }
  }

}

/// Let the labels decide when to stack instead of truncating buttons on
/// compact iPhones, with Display Zoom or when using larger text.
struct DownloadActions<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 16) { content.fixedSize(horizontal: true, vertical: false) }
      VStack(alignment: .leading, spacing: 12) { content }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct DownloadTotal: View {
  @Environment(ReaderContext.self) private var reader
  private let count: Int
  private let stored: Int64
  private let current: OfflineBook?

  init(_ books: [OfflineBook], active: ReaderID?) {
    count = books.count
    current = books.first { $0.id == active }
    stored = books.lazy.filter { $0.id != active }.downloadedBytes
  }

  var body: some View {
    let live = current.map { reader.downloads.displayedBytes($0) } ?? 0
    Text("\(count) 本 · " + bytes(stored + min(Int64.max - stored, live)))
  }
}

private struct DownloadRow: View {
  @Environment(ReaderContext.self) private var reader
  let copy: OfflineBook
  let add: @MainActor () -> Void
  let remove: @MainActor () -> Void

  private var downloads: Downloads { reader.downloads }
  private var active: Bool { downloads.active == copy.id || downloads.waiting.contains(copy.id) }
  private var playable: Bool { copy.valid && downloads.allowed }
  private var canAdd: Bool { reader.online && downloads.allowed && !active && copy.canExtend }
  private var canContinue: Bool { playable && !active && copy.status == .incomplete }

  var body: some View {
    let downloaded = downloads.displayedBytes(copy)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        BookArtwork(cover: copy.book.cover, title: copy.book.title, size: 240, radius: 10).frame(width: 60, height: 73)
        VStack(alignment: .leading, spacing: 6) {
          Text(copy.book.title).font(.headline).foregroundStyle(Color.ink).lineLimit(2)
          Text(downloads.state(copy)).font(.caption.bold()).foregroundStyle(playable ? Color.forest : Color.muted)
          if let parts = copy.selection {
            Text("本机 \(parts.ready.count) 集 · 已选 \(parts.requested.count) / \(copy.manifest.files.count)")
              .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
          }
          Text("\(bytes(downloaded)) / \(bytes(copy.targetBytes))").font(.caption.monospacedDigit()).foregroundStyle(
            Color.muted
          )
        }
        Spacer(minLength: 0)
        action
      }
      if !playable || active || copy.status == .incomplete {
        ProgressView(value: ListeningTime.fraction(downloaded, of: copy.targetBytes))
        HStack {
          if let slot = downloads.waiting.firstIndex(of: copy.id), downloads.active != copy.id {
            Text("等待队列 · 第 \(slot + 1) 位")
          } else if downloads.active == copy.id, let speed = downloads.bytesPerSecond, speed > 0 {
            Text(bytes(speed) + "/秒")
            if copy.targetBytes > downloaded {
              let remaining = min(604_800, (copy.targetBytes - downloaded) / speed)
              if remaining > 0 && remaining < 604_800 { Text("约剩 " + ListeningTime.duration(remaining * 1000)) }
            }
          }
          Spacer()
          Text(ListeningTime.percent(downloaded, of: copy.targetBytes))
        }
        .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
      }
      if copy.hasLocalAudio {
        Text("许可至 \(copy.expires.formatted(date: .abbreviated, time: .shortened))")
          .font(.caption).foregroundStyle(copy.valid ? Color.muted : Color.rust)
        if let local = downloads.positions[copy.id] {
          Text("本机位置 \(ListeningTime.clock(local.position.bookMs))\(local.localOnly ? " · 仅本机" : "")")
            .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
        }
      }
      if let issue = downloads.problems[copy.id] ?? copy.repairDescription {
        Text(issue).font(.caption).foregroundStyle(Color.rust)
      }
      if copy.selection != nil && (canAdd || (playable && active) || canContinue) {
        DownloadActions {
          if canAdd {
            downloadButton("追加下载", "plus.circle", action: add)
          }
          if playable && active {
            downloadButton("播放已下载", "play.fill") { play() }
          }
          if canContinue {
            downloadButton("继续下载", "arrow.down.circle") { downloads.resume(copy.id) }
              .disabled(!reader.online)
          }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(.borderless)
        .disabled(downloads.busy.contains(copy.id))
      }
      DownloadActions {
        if playable {
          NavigationLink(
            "专辑详情",
            value: ReaderRoute.book(copy.book.id, version: copy.id, preview: AlbumPreview(copy.book))
          )
        }
        if let slot = downloads.waiting.firstIndex(of: copy.id), slot > 0, downloads.active != copy.id {
          Button("优先下载") { downloads.prioritize(copy.id) }
        }
        if copy.status == .damaged && !active {
          Button("修复下载") { downloads.resume(copy.id) }
            .disabled(!reader.online || !downloads.allowed || downloads.busy.contains(copy.id))
        } else if reader.online && (copy.status != .incomplete || copy.hasLocalAudio) && !active {
          Button("更新许可与同步") { renew() }.disabled(!downloads.allowed || downloads.busy.contains(copy.id))
        }
        Button("移除", role: .destructive) { remove() }.disabled(downloads.busy.contains(copy.id))
      }
      .font(.subheadline.weight(.medium))
      .buttonStyle(.borderless)
    }
    .padding(.vertical, 9)
  }

  // Borderless list buttons on iOS 26 can collapse a Label to the icon.
  // Keep the distinction between appending new tracks and resuming a task.
  private func downloadButton(_ title: String, _ symbol: String, action: @escaping @MainActor () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: symbol).accessibilityHidden(true)
        Text(title)
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
  }

  @ViewBuilder
  private var action: some View {
    if active {
      SymbolButton("暂停下载", "pause.circle") { downloads.pause(copy.id) }.buttonStyle(.borderless)
    } else if downloads.busy.contains(copy.id) {
      ProgressView().frame(width: 44)
    } else if playable {
      SymbolButton("播放本机副本", "play.fill") {
        play()
      }
      .buttonStyle(.borderless).background(Color.foam, in: Circle())
    } else if copy.status == .incomplete || copy.status == .damaged {
      SymbolButton(
        copy.status == .damaged ? "修复下载" : "继续下载",
        copy.status == .damaged ? "arrow.clockwise.circle" : "arrow.down.circle"
      ) { downloads.resume(copy.id) }
      .disabled(!reader.online || !downloads.allowed).buttonStyle(.borderless)
    } else {
      Image(systemName: "lock").foregroundStyle(Color.muted).frame(width: 44)
    }
  }

  private func play() {
    reader.play(PlayRequest(copy.book.id, title: copy.book.title, download: copy.id))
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

func bytes(_ count: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}
