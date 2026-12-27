import SwiftUI

struct SyncScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<SyncConflict>()
  @State private var reviewing: SyncConflict?
  @State private var working = false
  @State private var problem: String?

  var body: some View {
    let queue = reader.progress
    List {
      Section {
        LabeledContent("待同步事件", value: "\(queue.pending) 条")
        if queue.pendingFinishes > 0 { LabeledContent("待确认听完标记", value: "\(queue.pendingFinishes) 本") }
        if reader.skips.pending > 0 {
          LabeledContent("待同步片头片尾", value: "\(reader.skips.pending) 本")
          if let issue = reader.skips.problem { StatusLine(issue) }
        }
        if reader.skips.damaged { StatusLine("部分片头片尾设置无法读取，已保留原文件。") }
        if let time = queue.lastSaved {
          LabeledContent("最近确认") { Text(time, format: .dateTime.hour().minute().second()) }
        }
        Button {
          Task { await retry() }
        } label: {
          if working || queue.syncing {
            ProgressView("正在同步")
          } else {
            Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
          }
        }.disabled(!reader.online || working || queue.syncing)
        if !queue.unsaved.isEmpty { StatusLine("有记录暂存在内存中，请释放设备空间后重试，暂时不要退出账号。") }
        if reader.bookmarks.damaged { StatusLine("部分书签草稿无法读取，已保留原文件。") }
        if queue.damaged { StatusLine("有本机进度文件无法读取，原文件已保留。其他书目可以继续同步。") }
        if let problem { StatusLine(problem) }
      } footer: {
        Text("收听记录按设备保存。网络恢复后自动补传，不会把快进、拖动或跳过的片段计入听时。")
      }

      if reader.online {
        Section("跨设备进度") {
          ForEach(store.items) { item in
            Button {
              reviewing = item
            } label: {
              ConflictRow(item: item)
            }
          }
          if store.loaded && store.items.isEmpty && store.problem == nil {
            Label("没有待处理的冲突", systemImage: "checkmark.circle").foregroundStyle(Color.muted)
          } else {
            PageFooter(store: store, empty: "没有待处理的冲突") { more in await load(more) }
          }
        }
      } else {
        Label("当前离线，联网后将继续同步并检查跨设备进度。", systemImage: "wifi.slash")
          .font(.subheadline).foregroundStyle(Color.muted)
      }
      if !reader.bookmarks.pending.isEmpty {
        Section("待同步书签") {
          ForEach(reader.bookmarks.pending) { note in PendingNoteRow(note: note) }
        }
      }
      if !queue.pendingBranches.isEmpty {
        Section("本机记录") {
          ForEach(queue.pendingBranches, id: \.id) { branch in
            VStack(alignment: .leading, spacing: 6) {
              Text(branch.title).font(.headline)
              Text("\(ListeningTime.clock(branch.last.bookMs)) · \(branch.events.count) 条未确认")
                .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
              if branch.completion != nil {
                Label("进度确认后将核对整书听完状态", systemImage: "checkmark.circle")
                  .font(.caption).foregroundStyle(Color.muted)
              }
              if branch.archived {
                Text("同步期限已过，记录保留在本机。").font(.caption).foregroundStyle(Color.rust)
              } else if let conflict = branch.conflict, reader.online {
                Button("查看冲突") {
                  Task {
                    do {
                      let fresh = try await reader.api.conflict(conflict)
                      if let result = fresh.resolution {
                        try queue.apply(result, branch: branch.id)
                        await load(false)
                      } else {
                        reviewing = fresh
                      }
                    } catch { problem = ReaderError.message(error) }
                  }
                }
              } else if let error = queue.problems[branch.id] {
                Text(error).font(.caption).foregroundStyle(Color.rust)
              }
            }.padding(.vertical, 3)
          }
        }
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("进度同步")
    .task(id: reader.online) { if reader.online { await load(false) } }
    .refreshable { await refresh() }
    .sheet(item: $reviewing, onDismiss: refreshConflicts) { entry in
      ResolveProgress(initial: entry)
    }
  }

  private func refreshConflicts() {
    guard reader.online else { return }
    Task { await load(false) }
  }

  private func refresh() async {
    if reader.online { await retry() } else { await reader.refresh() }
  }

  private func retry() async {
    guard !working else { return }
    working = true
    problem = nil
    reader.player.checkpoint()
    reader.bookmarks.retry(immediate: true)
    reader.skips.retry()
    for branch in reader.progress.pendingBranches {
      await reader.progress.flush(branch.id, immediate: true)
    }
    do { try await reader.sessions.recover() } catch { problem = ReaderError.message(error) }
    await reader.player.refreshPausedPosition()
    await load(false)
    working = false
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { cursor in try await reader.api.conflicts(cursor: cursor) }
  }
}

private struct ConflictRow: View {
  @Environment(ReaderContext.self) private var reader
  let item: SyncConflict
  @State private var title: String?

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 7) {
        Text(title ?? reader.progress.branches[item.branchId]?.title ?? "待确认的书目")
          .font(.headline).foregroundStyle(Color.ink)
        Text("本次收听 \(ListeningTime.clock(item.branchPosition.bookMs))")
        Text("站点记录 \(ListeningTime.clock(item.current.position?.bookMs ?? 0))")
      }
      .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
      Spacer()
      Image(systemName: "chevron.right").font(.caption)
    }
    .padding(.vertical, 5)
    .task(id: item.itemId) { title = try? await reader.api.book(item.itemId).title }
  }
}

private struct ResolveProgress: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let initial: SyncConflict
  @State private var latest: SyncConflict?
  @State private var book: BookDetail?
  @State private var busy = false
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      List {
        if let problem { StatusLine(problem) { Task { await reload() } } }
        if let latest {
          Section {
            option(latest.branchPosition, label: "保留本次收听位置", choice: .branch)
            option(latest.current.position, label: "保留站点最新位置", choice: .current)
          } header: {
            Text(book?.title ?? "选择续听位置")
          } footer: {
            Text("两边实际收听的时长都会保留。选择站点进度或指定章节后，这次收听尚未上传的部分只补记听时。")
          }
          .disabled(latest.currentMediaVersionId == nil || busy)
          if latest.currentMediaVersionId == nil {
            StatusLine("书目当前没有可用的音频版本，请稍后再处理。")
          } else if let timeline = book?.timeline, timeline.mediaVersionId == latest.currentMediaVersionId {
            Section("或指定当前版本的章节") {
              ForEach(timeline.sections) { chapter in
                Button(chapter.title) {
                  Task { await resolve(.position, at: timeline.position(at: chapter.startMs)) }
                }.disabled(busy)
              }
            }
          }
        } else if problem == nil {
          ProgressView()
        }
      }
      .navigationTitle("确认续听位置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("稍后处理") { dismiss() } } }
      .task { await reload() }
    }
    .interactiveDismissDisabled(busy)
  }

  private func option(_ point: Position?, label: String, choice: Resolution.Choice) -> some View {
    Button {
      Task { await resolve(choice) }
    } label: {
      VStack(alignment: .leading, spacing: 5) {
        Text(label).font(.headline)
        Text(ListeningTime.clock(point?.bookMs ?? 0)).font(.title3.monospacedDigit()).foregroundStyle(Color.ink)
        if let point, let layout = book?.timeline, layout.contains(point),
          let chapter = layout.chapter(at: point.bookMs)
        {
          Text(chapter.title).font(.caption).foregroundStyle(Color.muted)
        } else if let point, point.mediaVersionId != latest?.currentMediaVersionId {
          Text("来自旧音频版本").font(.caption).foregroundStyle(Color.rust)
        }
      }
    }
  }

  private func reload() async {
    do {
      let value = try await reader.api.conflict(initial.id)
      if let resolution = value.resolution {
        try reader.progress.apply(resolution, branch: value.branchId)
        dismiss()
        return
      }
      latest = value
      book = try? await reader.api.book(value.itemId)
      problem = nil
    } catch { problem = ReaderError.message(error) }
  }

  private func resolve(_ choice: Resolution.Choice, at point: Position? = nil) async {
    guard !busy, let latest else { return }
    busy = true
    defer { busy = false }
    do {
      let result = try await reader.api.resolve(latest, choice: choice, at: point)
      if result.branchMode == .historyOnly && reader.player.syncLease?.branchId == latest.branchId {
        reader.player.stop()
      }
      try reader.progress.apply(result, branch: latest.branchId)
      reader.library.changes += 1
      reader.message = "续听位置已更新。"
      dismiss()
    } catch {
      await reload()
      problem = ReaderError.message(error)
    }
  }
}
