import SwiftUI

/// Read-only chapters are plain text, with the same contrast as the live
/// directory. No disabled play action is announced for a cached chapter.
struct ChapterEntry: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  let timeline: Timeline
  let index: Int
  let position: Int64
  let browsing: Bool
  let onDevice: Bool
  var beforePlaying: () -> Void = {}

  var body: some View {
    let chapter = timeline.sections[index]
    let row = ChapterRow(book: book, chapter: chapter, number: index + 1, progress: position, browsing: browsing)
    if browsing {
      row
        .accessibilityElement(children: .combine)
        .accessibilityHint("缓存章节，仅供浏览")
        .accessibilityIdentifier("album.cached.chapter.\(index + 1)")
    } else {
      Button {
        beforePlaying()
        reader.play(
          PlayRequest(
            book.id,
            title: book.title,
            position: timeline.position(at: chapter.startMs),
            download: onDevice ? timeline.mediaVersionId : nil,
            fromDirectory: true
          ),
          preview: AlbumPreview(book)
        )
      } label: {
        row
      }
      .buttonStyle(.plain)
      .disabled(
        !book.canPlay || !reader.rules.webPlayback || (onDevice && !reader.downloads.hasChapter(chapter, in: book))
      )
      .accessibilityIdentifier("album.play.chapter.\(index + 1)")
    }
  }
}

private struct ChapterRow: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  let book: BookDetail
  let chapter: Chapter
  let number: Int
  let progress: Int64
  var browsing = false

  var body: some View {
    let player = reader.player
    let same = book.id == player.book?.id && book.mediaVersionId == player.timeline?.mediaVersionId
    let selected =
      same ? player.chapter?.id == chapter.id : progress > 0 && book.timeline?.chapter(at: progress)?.id == chapter.id
    let playing = selected && same && player.state == .playing
    let ms = selected && same ? player.clockMs : progress
    let missing = !browsing && !reader.online && !reader.downloads.hasChapter(chapter, in: book)
    HStack(spacing: 10) {
      Group {
        if playing {
          Image(systemName: "waveform").font(.system(size: 18))
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: motion)
            .accessibilityLabel("正在播放")
        } else {
          Text("\(number)").font(.caption.monospacedDigit()).minimumScaleFactor(0.65)
        }
      }.frame(width: 32).foregroundStyle(selected ? Color.forest : Color.muted)
      VStack(alignment: .leading, spacing: 5) {
        Text(chapter.title).font(.subheadline.weight(selected ? .semibold : .regular))
          .lineLimit(2).multilineTextAlignment(.leading)
          .foregroundStyle(selected ? Color.forest : Color.ink)
        if selected && ms > chapter.startMs {
          ProgressView(value: ListeningTime.fraction(ms - chapter.startMs, of: chapter.durationMs))
        }
      }
      Spacer()
      Text(missing ? "未下载" : ListeningTime.clock(chapter.durationMs))
        .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
    }
    .padding(.horizontal, 10).frame(minHeight: 52)
    .background(selected ? Color.foam : .clear, in: RoundedRectangle(cornerRadius: 12))
    .contentShape(Rectangle())
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct ChapterSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @Environment(\.readerMotion) private var motion
  let book: BookDetail
  let position: Int64
  var preferLocal = false
  var browsing = false
  @State private var localChoice: Bool?
  private var localOnly: Bool { !browsing && (localChoice ?? (preferLocal || !reader.online)) }
  @State private var text = ""
  @State private var reverse = false
  @State private var visible: [Int] = []
  @State private var applied: ChapterLookup?
  @State private var pending: ReaderID?
  @State private var choosing = false

  var body: some View {
    NavigationStack {
      if let timeline = book.timeline {
        directory(timeline)
          .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "章节名、集数或范围，如 5-12")
          .readerPage("目录 · \(timeline.sections.count) 集")
          .sheet(isPresented: $choosing) {
            TrackPicker(
              book: book,
              timeline: timeline,
              preferLocal: localOnly,
              startMs: position,
              completed: { dismiss() }
            )
          }
      }
    }
    .onChange(of: browsing) { _, readOnly in if readOnly { choosing = false } }
    .presentationDetents([.large])
  }

  private func directory(_ timeline: Timeline) -> some View {
    let player = reader.player
    let same = player.book?.id == book.id && player.timeline?.mediaVersionId == timeline.mediaVersionId
    let selected = same ? player.chapter?.id : (position > 0 ? timeline.chapter(at: position)?.id : nil)
    let local = browsing ? nil : reader.downloads.localTracks(in: book)
    let onDevice = !browsing && (!reader.online || localOnly)
    let available: Set<Int>? = localOnly ? (local == nil ? [] : local?.available) : nil
    let query = ChapterSearch(
      term: text.trimmingCharacters(in: .whitespacesAndNewlines),
      reversed: reverse,
      available: available
    )
    let lookup = ChapterLookup(query: query, timeline: timeline)
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 4) {
          if local?.available != nil || (reader.online && (local != nil || localOnly)) {
            Toggle(isOn: Binding(get: { localOnly }, set: { localChoice = $0 })) {
              Label("仅看本机可听", systemImage: "iphone")
            }.font(.subheadline).frame(minHeight: 44).padding(.horizontal, 10)
          }
          if browsing {
            Label("缓存目录 · 联网刷新后可播放", systemImage: "text.book.closed")
              .font(.caption).foregroundStyle(Color.muted).padding(.vertical, 8)
          }
          if lookup != applied {
            ProgressView().frame(minHeight: 80)
          } else if localOnly && local == nil {
            ContentUnavailableView("本机副本暂不可用", systemImage: "iphone", description: Text("请检查下载和离线许可。"))
          } else if visible.isEmpty, query.term.isEmpty, available != nil {
            ContentUnavailableView(
              "本机没有匹配章节",
              systemImage: "iphone",
              description: Text("已下载音轨中没有章节起点，可从批量选集播放。")
            )
          } else if visible.isEmpty {
            ContentUnavailableView.search(text: text)
          } else {
            if !query.term.isEmpty || available != nil {
              Text("找到 \(visible.count) 集").font(.caption).foregroundStyle(Color.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
            }
            ForEach(visible, id: \.self) { index in
              if timeline.sections.indices.contains(index) {
                ChapterEntry(
                  book: book,
                  timeline: timeline,
                  index: index,
                  position: position,
                  browsing: browsing,
                  onDevice: onDevice
                ) { dismiss() }
                .id(timeline.sections[index].id)
              }
            }
          }
        }.padding(.horizontal, 15).padding(.bottom, 20)
      }
      .scrollDismissesKeyboard(.interactively)
      .task(id: lookup) {
        guard lookup != applied, let found = try? await query.results(in: timeline), !Task.isCancelled else { return }
        visible = found
        applied = lookup
      }
      .onChange(of: applied) { previous, current in
        guard let current = current?.query, applied?.timeline == timeline else { return }
        let match = selected.flatMap { id in
          visible.contains { timeline.sections.indices.contains($0) && timeline.sections[$0].id == id } ? id : nil
        }
        let target =
          pending ?? (current.term.isEmpty && (previous == nil || previous?.query.reversed != reverse) ? match : nil)
        pending = nil
        if let target {
          proxy.scrollTo(target, anchor: .center)
        } else if let index = visible.first, timeline.sections.indices.contains(index) {
          proxy.scrollTo(timeline.sections[index].id, anchor: .top)
        }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if available == nil, !timeline.chapterGroups.isEmpty {
            Menu {
              ForEach(timeline.chapterGroups, id: \.lowerBound) { group in
                Button("\(group.lowerBound + 1) – \(group.upperBound) 集") {
                  let index = reverse ? group.upperBound - 1 : group.lowerBound
                  locate(timeline.sections[index].id, proxy: proxy)
                }
              }
            } label: {
              Image(systemName: "number")
            }.accessibilityLabel("分段跳转")
          }
          Button {
            if let selected { locate(selected, proxy: proxy) }
          } label: {
            Image(systemName: "scope")
          }.accessibilityLabel("定位当前章节").disabled(
            selected == nil
              || (available != nil
                && !visible.contains { timeline.sections.indices.contains($0) && timeline.sections[$0].id == selected })
          )
          Menu {
            Button(reverse ? "按正序排列" : "按倒序排列", systemImage: "arrow.up.arrow.down") { reverse.toggle() }
            if !browsing && book.canPlay && reader.rules.webPlayback {
              Button("批量选集", systemImage: "checklist") { choosing = true }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.accessibilityLabel("排序与选集")
        }
      }
    }
  }

  private func locate(_ id: ReaderID, proxy: ScrollViewProxy) {
    if applied?.query.term.isEmpty == true {
      pending = nil
      text = ""
      withAnimation(motion ? .easeOut(duration: 0.2) : nil) { proxy.scrollTo(id, anchor: .center) }
    } else {
      pending = id
      text = ""
    }
  }
}

struct TrackPicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  let timeline: Timeline
  var destination: BookCollection?
  var downloading = false
  var preferLocal = false
  var startMs: Int64? = nil
  var completed: (() -> Void)?
  @State private var reviewing = false
  @State private var localChoice: Bool?
  private var localOnly: Bool {
    !downloading && destination == nil && (!reader.online || (localChoice ?? preferLocal))
  }
  @State private var selection: Set<ReaderID> = []
  @State private var text = ""
  @State private var problem: String?
  @State private var add = false
  @State private var saving = false
  @State private var results: TrackResults?
  @State private var sizes: [ReaderID: Int64] = [:]
  @State private var applied: Filter?
  private struct Filter: Equatable {
    let term: String
    let online: Bool
    let local: Bool
    let available: Set<Int>?
    let parts: DownloadSelection?
  }
  @State private var included = Set<ReaderID>()

  var body: some View {
    let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let copy = reader.downloads.books[timeline.mediaVersionId]
    let local = reader.downloads.localTracks(in: book)
    let permitted: Set<Int>? = localOnly ? (local == nil ? [] : local?.available) : nil
    let filter = Filter(
      term: term,
      online: reader.online,
      local: localOnly,
      available: permitted,
      parts: downloading ? copy?.selection : nil
    )
    let shown = results?.tracks ?? []
    NavigationStack {
      List {
        if let problem { StatusLine(problem) }
        if !downloading, destination == nil, reader.online, local != nil || localOnly {
          Section {
            Toggle("仅看本机可听", isOn: Binding(get: { localOnly }, set: { localChoice = $0 }))
          }
        }
        if downloading {
          Section {
            Text(book.title).font(.headline)
            if let copy, let plan = copy.selection {
              Text("已选入下载 \(plan.requested.count) 集 · 可收听 \(copy.valid ? plan.ready.count : 0) 集")
                .foregroundStyle(Color.muted)
            }
          } footer: {
            Text("按原始音轨下载，可输入 2、5-12、18 批量选择。已有文件会先校验。")
          }
        }
        if let destination {
          Section {
            Text(book.title).font(.headline)
            Button("整本加入「\(destination.title)」", systemImage: "books.vertical") {
              Task { await join(destination, members: [CollectionMember(book.id)]) }
            }.disabled(!reader.online || destination.missing([CollectionMember(book.id)]).isEmpty)
          }
        }
        if destination == nil || reader.rules.collectionTracks == true {
          Section {
            if applied != filter {
              ProgressView().frame(maxWidth: .infinity, minHeight: 60)
            } else if localOnly && local == nil {
              ContentUnavailableView(
                "没有可听的本机音频",
                systemImage: "iphone",
                description: Text("请联网复核许可或补充下载。")
              )
            } else if shown.isEmpty {
              ContentUnavailableView("没有匹配的单集", systemImage: "magnifyingglass", description: Text("输入标题或集数，例如 1,5-12。"))
            } else {
              ForEach(shown) { track in row(track) }
            }
          } header: {
            selectionHeader(filter)
          }
        }
      }
      .searchable(text: $text, prompt: "集名、集数或范围，例如 5-12")
      .task(id: filter) {
        guard applied != filter else { return }
        var existing = destination?.existingTracks(in: book.id) ?? []
        if downloading, let copy {
          if let parts = copy.selection {
            existing = Set(timeline.tracks.lazy.filter { parts.requested.contains($0.ordinal) }.map(\.id))
          } else {
            existing = Set(timeline.tracks.map(\.id))
          }
        }
        let permitted = filter.available
        guard
          let found = try? await TrackResults.matching(term, in: timeline, excluding: existing, available: permitted),
          !Task.isCancelled
        else { return }
        selection.subtract(existing)
        if let permitted {
          selection = selection.intersection(timeline.tracks.lazy.filter { permitted.contains($0.ordinal) }.map(\.id))
        }
        #if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
        let screen = ProcessInfo.processInfo.environment["AUDNEXT_SCREEN"] ?? ""
        if downloading, applied == nil, ["choose-download", "large-choose-download", "review-tracks"].contains(screen) {
          selection = Set(found.tracks.prefix(2).map(\.id))
          if screen == "review-tracks" { reviewing = true }
        }
        #endif
        included = existing
        results = found
        applied = filter
      }
      .task(id: reader.online) {
        guard downloading && reader.online else { return }
        if let copy {
          sizes = copy.manifest.trackSizes
        } else if let manifest = try? await reader.api.downloadManifest(for: book), !Task.isCancelled {
          sizes = manifest.trackSizes
        }
      }
      .safeAreaInset(edge: .bottom) {
        if destination == nil || reader.rules.collectionTracks == true {
          actions.padding(16).background(.bar).disabled(filter != applied || (localOnly && local == nil))
        }
      }
      .disabled(saving)
      .scrollContentBackground(.hidden)
      .readerPage(downloading ? "选集下载" : "选择音轨")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(saving) }
        ToolbarItem(placement: .topBarTrailing) {
          Button("清空") { selection.removeAll() }.disabled(selection.isEmpty || saving)
        }
      }
    }
    .interactiveDismissDisabled(saving)
    .sheet(isPresented: $add) { AddToCollection(members: members) }
    .sheet(isPresented: $reviewing) {
      TrackSelectionReview(timeline: timeline, sizes: sizes, selection: $selection)
    }
  }

  private var startOrdinal: Int {
    if reader.player.book?.id == book.id, reader.player.timeline?.mediaVersionId == timeline.mediaVersionId,
      let current = reader.player.track
    {
      return current.ordinal
    }
    let local = reader.downloads.positions[timeline.mediaVersionId]?.position.bookMs
    let time = startMs ?? local ?? 0
    return timeline.track(at: time).ordinal
  }

  private func selectionHeader(_ filter: Filter) -> some View {
    let matching = results?.ids ?? []
    let checked = !matching.isEmpty && matching.isSubset(of: selection)
    let count = Text("\(results?.tracks.count ?? 0) 集")
    let actions = Group {
      if timeline.tracks.count > 5, let results, applied == filter {
        QuickTrackSelection(results: results, start: filter.term.isEmpty ? startOrdinal : 1, selection: $selection)
      }
      Button {
        if checked { selection.subtract(matching) } else { selection.formUnion(matching) }
      } label: {
        Text(checked ? "取消全选结果" : "全选结果").frame(minHeight: 44).contentShape(Rectangle())
      }.disabled(matching.isEmpty || applied != filter)
    }
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        count.fixedSize()
        Spacer(minLength: 0)
        actions.fixedSize(horizontal: true, vertical: false)
      }
      VStack(alignment: .leading, spacing: 4) {
        count
        HStack(spacing: 16) { actions }
      }
    }
  }

  private func row(_ track: Track) -> some View {
    let selected = selection.contains(track.id)
    let present = included.contains(track.id)
    return Button {
      if selected { selection.remove(track.id) } else { selection.insert(track.id) }
    } label: {
      HStack {
        Image(systemName: selected || present ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Color.forest : Color.muted)
        Text("\(track.ordinal)").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
        Text(track.title).foregroundStyle(Color.ink).lineLimit(2)
        Spacer()
        Text(present ? "已加入" : (sizes[track.id].map { bytes($0) } ?? ListeningTime.clock(track.durationMs))).font(
          .caption.monospacedDigit()
        ).foregroundStyle(
          Color.muted
        )
      }
    }.disabled(present).accessibilityAddTraits(selected || present ? .isSelected : [])
  }

  private var members: [CollectionMember] {
    timeline.tracks.filter { selection.contains($0.id) }.map { CollectionMember(book.id, track: $0.id) }
  }

  private var actions: some View {
    VStack(spacing: 8) {
      HStack {
        if selection.isEmpty {
          Text(selectionLabel).font(.caption).foregroundStyle(Color.muted)
        } else {
          Button {
            reviewing = true
          } label: {
            HStack(spacing: 4) {
              Text(selectionLabel)
              Image(systemName: "chevron.right").imageScale(.small)
            }.font(.caption.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
          }.accessibilityHint("查看和取消已选单集")
        }
        Spacer(minLength: 0)
        if saving {
          ProgressView()
        } else if downloading {
          if reader.downloads.needsWiFi { Text("等待 Wi-Fi").font(.caption).foregroundStyle(Color.muted) }
        } else if let destination {
          Button("加入当前书单") { Task { await join(destination, members: members) } }
            .disabled(!reader.online || selection.isEmpty)
        } else {
          if reader.player.current != nil && reader.player.resumeChoice == nil && book.canPlay
            && reader.rules.webPlayback
          {
            Menu("加入连播") {
              QueueActions(entries: { requests }, added: { dismiss() })
            }.disabled(selection.isEmpty)
          }
          if reader.online && reader.rules.collectionTracks == true {
            Button("加入书单") { add = true }.disabled(selection.isEmpty)
          }
        }
      }.font(.subheadline.weight(.medium)).frame(minHeight: 40)
      if downloading {
        Button("下载所选单集") { Task { await downloadSelected() } }.buttonStyle(PrimaryButtonStyle())
          .disabled(!reader.online || !reader.downloads.allowed || selection.isEmpty || saving)
      } else if destination == nil && book.canPlay && reader.rules.webPlayback {
        Button(localOnly ? "按集数播放本机音频" : "按集数顺序播放") { play() }
          .buttonStyle(PrimaryButtonStyle()).disabled(selection.isEmpty)
      }
    }
  }

  private var selectionLabel: String {
    let title = "已选 \(selection.count) 集"
    guard downloading && !selection.isEmpty && !sizes.isEmpty else { return title }
    let sum = selection.reduce(Int64(0)) { total, id in total + (sizes[id] ?? 0) }
    return title + " · " + bytes(sum)
  }

  private func downloadSelected() async {
    guard !saving, !selection.isEmpty else { return }
    saving = true
    defer { saving = false }
    do {
      try await reader.downloads.enqueue(book, tracks: selection)
      reader.message = "已加入下载队列 · \(selection.count) 集"
      dismiss()
    } catch { problem = ReaderError.message(error) }
  }

  private func join(_ list: BookCollection, members: [CollectionMember]) async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    do {
      let latest = try await reader.lists.load(online: true, tracks: reader.rules.collectionTracks == true)
      guard let target = latest.first(where: { $0.id == list.id }) else { throw ReaderError.explanation("找不到这份书单。") }
      let count = try await reader.api.appendToCollection(
        target,
        title: target.title,
        tracks: reader.rules.collectionTracks == true,
        members: members
      )
      reader.library.collectionsChanged += 1
      reader.message = count > 0 ? "已加入书单，共 \(count) 项。" : "已在这份书单中。"
      dismiss()
      completed?()
    } catch {
      reader.library.collectionsChanged += 1
      problem = ReaderError.message(error)
    }
  }

  private var requests: [PlayRequest] {
    timeline.tracks.compactMap { track -> PlayRequest? in
      guard selection.contains(track.id) else { return nil }
      return PlayRequest(
        book.id,
        title: book.title,
        selection: TrackSelection(version: timeline.mediaVersionId, track: track),
        download: localOnly ? timeline.mediaVersionId : nil
      )
    }
  }

  private func play() {
    let entries = requests
    guard let first = entries.first else { return }
    if localOnly {
      guard let local = reader.downloads.localTracks(in: book), local.version == timeline.mediaVersionId,
        entries.allSatisfy({ request in
          guard let track = request.selection?.track else { return false }
          return local.available?.contains(track.ordinal) != false
        })
      else {
        problem = "所选音频已变化，请重新选择本机可听的集数。"
        return
      }
    }
    dismiss()
    completed?()
    reader.play(first, then: Array(entries.dropFirst()), preview: AlbumPreview(book))
  }
}
