import SwiftUI

struct DownloadBatchSheet: View {
  @Environment(\.dismiss) private var dismiss
  let mode: DownloadBatch.Mode
  let reader: ReaderContext
  @State private var choices: [OfflineBook]
  @State private var selected: Set<ReaderID>
  @State private var confirming = false
  @State private var work = DownloadBatch()
  @State private var search = ""

  init(mode: DownloadBatch.Mode, reader: ReaderContext) {
    self.mode = mode
    self.reader = reader
    let options = reader.downloads.ordered(by: reader.settings.downloadSort)
      .filter { mode.eligible($0, downloads: reader.downloads, player: reader.player) }
    _choices = State(initialValue: options)
    _selected = State(initialValue: mode == .check ? Set(options.filter { $0.needsCheck() }.map(\.id)) : [])
  }

  private var verify: Bool { mode == .check }
  private var chosen: [OfflineBook] { choices.filter { selected.contains($0.id) } }
  private var available: Bool { reader.online && reader.downloads.allowed }

  var body: some View {
    NavigationStack {
      Group {
        if work.total > 0 {
          report
        } else if choices.isEmpty {
          ContentUnavailableView(
            verify ? "没有可复核的许可" : "暂无可整理的下载",
            systemImage: verify ? "checkmark.shield" : "internaldrive",
            description: Text(verify ? "已自动跳过正在下载的书。" : "正在收听、下载或等待下载的书已排除。")
          )
        } else {
          picker
        }
      }
      .navigationTitle(mode.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(work.total == 0 ? "取消" : "完成") { dismiss() }.disabled(work.running)
        }
      }
    }
    .onDisappear { if work.running { work.stop() } }
    .interactiveDismissDisabled(work.running)
  }

  private var picker: some View {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = choices.filter { query.isEmpty || $0.book.title.localizedStandardContains(query) }
    let ids = Set(results.map(\.id))
    let all = ids.isSubset(of: selected)
    return List {
      Section {
        if verify {
          Text(available ? "已预选过期和 3 天内到期的许可。复核只更新许可，无需重新下载音频。" : "请联网并确认站点允许下载后再复核。")
        } else {
          Text("已排除正在播放、下载或排队的书。移除本机音频不会删除站点原件、书签或收听进度。")
        }
      }.font(.subheadline).foregroundStyle(Color.muted)

      Section {
        if results.isEmpty { Text("没有符合条件的书目").foregroundStyle(Color.muted) }
        ForEach(results) { copy in
          Button {
            if !selected.insert(copy.id).inserted { selected.remove(copy.id) }
          } label: {
            HStack(spacing: 12) {
              Image(systemName: selected.contains(copy.id) ? "checkmark.circle.fill" : "circle").font(.title2)
              VStack(alignment: .leading, spacing: 5) {
                Text(copy.book.title).font(.headline).foregroundStyle(Color.ink)
                Text(status(copy)).font(.caption).foregroundStyle(copy.needsCheck() ? Color.rust : Color.muted)
              }
              Spacer()
              Text(bytes(copy.downloaded)).font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
            }
            .contentShape(Rectangle()).frame(minHeight: 53)
          }
          .accessibilityAddTraits(selected.contains(copy.id) ? .isSelected : [])
        }
      } header: {
        HStack {
          Text("共 \(results.count) 本")
          Spacer()
          Button(all ? "取消全选" : (query.isEmpty ? "全选" : "全选搜索结果")) {
            if all { selected.subtract(ids) } else { selected.formUnion(ids) }
          }.disabled(results.isEmpty)
        }.font(.subheadline.weight(.medium))
      }
    }
    .searchable(text: $search, prompt: "搜索本机书名")
    .safeAreaInset(edge: .bottom) { actions }
  }

  private func status(_ copy: OfflineBook) -> String {
    guard copy.valid else { return copy.label }
    return "许可至 " + copy.expires.formatted(date: .abbreviated, time: .omitted)
  }

  private var actions: some View {
    let rows = chosen
    return VStack(spacing: 9) {
      Text("共选中 \(rows.count) 本 · " + bytes(rows.downloadedBytes))
        .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
      Button(role: verify ? nil : .destructive) {
        if verify { run(rows) } else { confirming = true }
      } label: {
        Text(verify ? "联网复核" : "移除所选下载").frame(maxWidth: .infinity, minHeight: 34)
      }.buttonStyle(.borderedProminent).disabled(rows.isEmpty || (verify && !available))
    }
    .padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
    .confirmationDialog("移除 \(rows.count) 本本机下载？", isPresented: $confirming, titleVisibility: .visible) {
      Button("移除所选下载", role: .destructive) { run(rows) }
    } message: {
      Text("预计释放 " + bytes(rows.downloadedBytes) + "。此操作会删除音频和本机副本，需要重新下载才能离线收听。")
    }
  }

  private func run(_ rows: [OfflineBook]) {
    Task { await work.run(mode, copies: rows, downloads: reader.downloads, player: reader.player) }
  }

  private var report: some View {
    List {
      Section {
        if work.running {
          ProgressView(value: Double(work.handled), total: Double(max(1, work.total))) {
            Text(work.current ?? mode.title).lineLimit(2)
          }
          Text("已处理 \(work.handled) / \(work.total) 本").font(.subheadline.monospacedDigit())
          Button(work.stopping ? "将在当前书目处理完后停止" : "停止后续处理") { work.stop() }.disabled(work.stopping)
        } else {
          Label(
            verify ? "\(work.succeeded) 本许可可用" : "已移除 \(work.succeeded) 本 · " + bytes(work.bytes),
            systemImage: "checkmark.circle"
          ).font(.headline)
          if work.total > work.handled { Text("还有 \(work.total - work.handled) 本未处理。") }
        }
      }
      if !work.issues.isEmpty {
        Section("需处理 · \(work.issues.count) 本") {
          ForEach(work.issues) { issue in
            VStack(alignment: .leading, spacing: 5) {
              Text(issue.title).font(.headline)
              Text(issue.message).font(.subheadline).foregroundStyle(Color.rust)
            }
          }
        }
      }
    }
  }
}
