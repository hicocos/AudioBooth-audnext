import SwiftUI

struct SpeedPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var preview: Double?
  @Environment(\.readerMotion) private var motion
  @Namespace private var selectedSpeed
  var editingDefault = false
  private var current: Double { editingDefault ? reader.settings.speed : reader.player.speed }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          HStack(spacing: 20) {
            SymbolButton("减速 0.05 倍", "minus") { step(-1) }
              .background(Color.foam, in: Circle()).disabled(current <= 0.5 || preview != nil)
            Text((preview ?? current).formatted(.number.precision(.fractionLength(1...2))) + "×")
              .font(.system(size: 42, weight: .semibold, design: .rounded))
              .foregroundStyle(Color.forest)
              .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
              .frame(minWidth: 120)
            SymbolButton("加速 0.05 倍", "plus") { step(1) }
              .background(Color.foam, in: Circle()).disabled(current >= 3 || preview != nil)
          }
          Slider(value: Binding(get: { preview ?? current }, set: { preview = $0 }), in: 0.5...3, step: 0.05) {
            editing in
            if !editing, let preview { set(preview); self.preview = nil }
          }
          .accessibilityLabel("播放倍速")
          .accessibilityValue(current.formatted() + " 倍")
          .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
          }
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 66))], spacing: 10) {
            ForEach([0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3] as [Double], id: \.self) { value in
              let selected = abs(current - value) < 0.001
              Button {
                withAnimation(motion ? .snappy(duration: 0.22) : nil) { set(value) }
              } label: {
                Text(value.formatted() + "×").font(.subheadline.weight(.medium))
                  .frame(maxWidth: .infinity, minHeight: 44)
                  .foregroundStyle(selected ? Color.onForest : Color.ink)
                  .background {
                    if selected {
                      RoundedRectangle(cornerRadius: 12).fill(Color.forest).matchedGeometryEffect(
                        id: "speed",
                        in: selectedSpeed
                      )
                    }
                  }
                  .background(Color.mist, in: RoundedRectangle(cornerRadius: 12))
                  .accessibilityAddTraits(selected ? .isSelected : [])
              }
            }
          }
          if !editingDefault, let entry = reader.player.current {
            VStack(alignment: .leading, spacing: 6) {
              Toggle(
                "这本书单独记住倍速",
                isOn: Binding(
                  get: { reader.settings.customSpeed(for: entry.itemId) != nil },
                  set: { reader.player.useAlbumSpeed($0) }
                )
              )
              Text("《" + entry.title + "》 · 默认倍速 " + reader.settings.speed.formatted() + "×")
                .lineLimit(2).font(.caption).foregroundStyle(Color.muted)
            }.readerCard(inset: 14)
          }
        }.padding(22)
      }
      .scrollBounceBehavior(.basedOnSize)
      .navigationTitle(editingDefault ? "默认播放倍速" : "播放倍速")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
    .presentationDetents([.height(430), .large])
  }

  private func step(_ delta: Double) {
    set(min(3, max(0.5, ((current * 20).rounded() + delta) / 20)))
  }

  private func set(_ rate: Double) {
    let speed = (rate * 100).rounded() / 100
    reader.player.setSpeed(speed, defaultOnly: editingDefault)
  }
}

struct PlaybackQueueSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  @State private var matches: [PlayRequest] = []
  @State private var finished: Search?
  @State private var stopping = false
  @State private var clearing: QueueAnchor?
  @State private var editMode = EditMode.inactive
  @State private var undo: QueueEdit?
  @State private var lastLocated: CollectionMember?
  @State private var saving: SavedItems?
  @State private var problem: String?

  private struct SavedItems: Identifiable {
    let id = ReaderID()
    let members: [CollectionMember]
  }

  private struct Search: Equatable {
    let sequence: ReaderID
    let current: CollectionMember?
    let query: String
  }
  private var player: ReaderPlayer { reader.player }

  var body: some View {
    let input = Search(
      sequence: player.sequenceID,
      current: player.current?.id,
      query: search.trimmingCharacters(in: .whitespacesAndNewlines)
    )
    NavigationStack {
      ScrollViewReader { proxy in
        List {
          if let problem { StatusLine(problem) }
          if input.query.isEmpty {
            contents
          } else if finished != input {
            ProgressView("正在查找")
          } else if matches.isEmpty {
            ContentUnavailableView.search(text: input.query)
          } else {
            Section("搜索结果 · \(matches.count) 项") {
              ForEach(matches) { entry in
                if player.current?.id == entry.id {
                  current(entry)
                } else {
                  row(entry)
                    .contextMenu {
                      if player.queue.contains(where: { $0.id == entry.id }) { editActions(entry) }
                    }
                }
              }
            }
          }
        }
        .environment(\.editMode, $editMode)
        .task(id: input) {
          if input.query.isEmpty {
            matches = []
            finished = nil
            if !player.preceding.isEmpty, let current = player.current, lastLocated != current.id {
              proxy.scrollTo(current.id, anchor: .center)
            }
            lastLocated = player.current?.id
            return
          }
          editMode = .inactive
          lastLocated = nil
          guard let current = player.current else { return }
          do {
            try await Task.sleep(for: .milliseconds(130))
            let entries = player.preceding + [current] + player.queue
            let results = try await PlayRequest.matching(input.query, in: entries)
            try Task.checkCancellation()
            matches = results
            finished = input
          } catch {}
        }
      }
      .searchable(text: $search, prompt: "搜索书名、音轨或集数")
      .scrollContentBackground(.hidden)
      .readerPage("当前连播")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if let undo, undo.anchor == player.queueAnchor {
            Button("撤销上次编辑", systemImage: "arrow.uturn.backward") {
              player.undoQueueEdit(undo)
              self.undo = nil
            }.labelStyle(.iconOnly)
          }
          if editMode.isEditing {
            Button("排好", systemImage: "checkmark") { editMode = .inactive }.labelStyle(.iconOnly)
          } else {
            options
          }
        }
      }
    }
    .onChange(of: player.current?.id) { _, current in
      undo = nil
      editMode = .inactive
      if current == nil { dismiss() }
    }
    .sheet(item: $saving) { value in
      AddToCollection(
        members: value.members,
        capturedTitle: "本次选中 \(value.members.count) 项。书单会按专辑归组，同一专辑按集数排列。"
      )
    }
    .confirmationDialog(
      player.moreFavorites ? "清空接下来的内容并停止加载后续收藏？" : "清空接下来的 \(player.queue.count) 项？",
      isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
      titleVisibility: .visible,
      presenting: clearing
    ) { anchor in
      Button("清空接下来", role: .destructive) {
        if let edit = player.clearUpcoming(at: anchor) { undo = edit } else { problem = "播放内容已变化，请重新选择。" }
      }
    } message: { _ in
      Text("正在播放的内容和之前的条目都会保留，不影响原书单。")
    }
    .confirmationDialog("停止播放并清除本次连播记录？", isPresented: $stopping, titleVisibility: .visible) {
      Button("结束连播", role: .destructive) {
        player.stop(); dismiss()
      }
    } message: {
      Text("书单和收藏不会改变。")
    }
    .presentationDetents([.medium, .large])
  }

  private var options: some View {
    Menu {
      if player.queue.count > 1 {
        Button("拖动排序", systemImage: "arrow.up.arrow.down") {
          search = ""
          editMode = .active
        }
      }
      if reader.online {
        Button(player.moreFavorites ? "已加载的加入书单" : "全部加入书单", systemImage: "text.badge.plus") {
          save(fromCurrent: false)
        }
        if !player.preceding.isEmpty {
          Button(player.moreFavorites ? "从当前项加到已加载末尾" : "从当前项加入书单", systemImage: "text.append") {
            save(fromCurrent: true)
          }
        }
      }
      if player.hasFollowing {
        Button("清空接下来", systemImage: "minus.circle") { clearing = player.queueAnchor }
      }
      Divider()
      Button("结束连播", systemImage: "stop.circle", role: .destructive) { stopping = true }
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .accessibilityLabel("管理连播")
  }

  private func save(fromCurrent: Bool) {
    do {
      problem = nil
      let members = try player.collectionMembers(
        fromCurrent: fromCurrent,
        tracks: reader.rules.collectionTracks == true
      )
      saving = SavedItems(members: members)
    } catch {
      problem = ReaderError.message(error)
    }
  }

  @ViewBuilder private func editActions(_ entry: PlayRequest) -> some View {
    if entry.id != player.queue.first?.id {
      Button("下一项播放", systemImage: "text.line.first.and.arrowtriangle.forward") {
        undo = player.editUpcoming(entry.id, playNext: true)
      }
    }
    Button("移出连播", systemImage: "minus.circle", role: .destructive) {
      undo = player.editUpcoming(entry.id, playNext: false)
    }
  }

  @ViewBuilder
  private var contents: some View {
    let anchor = player.queueAnchor
    if !player.preceding.isEmpty {
      Section("之前 · \(player.preceding.count) 项") {
        ForEach(player.preceding) { entry in row(entry) }
      }
    }
    if let entry = player.current {
      Section("当前 · \(player.sequenceOffset + 1) / \(player.selectionCount)") {
        current(entry)
      }
    }
    Section {
      if player.checkingFavorites {
        ProgressView("正在核对收藏音频")
      } else if let issue = player.favoriteIssue {
        if player.favoriteRetry != nil { StatusLine(issue) { player.retryFavorites() } } else { StatusLine(issue) }
      } else if player.queue.isEmpty && player.moreFavorites {
        Button("切到下一集收藏", systemImage: "forward.end.fill") {
          player.next()
          dismiss()
        }
      } else if player.queue.isEmpty {
        Text("当前连播已到最后一项。").foregroundStyle(Color.muted)
      }
      ForEach(player.queue) { entry in
        row(entry)
          .swipeActions(allowsFullSwipe: false) { editActions(entry) }
          .contextMenu { editActions(entry) }
      }
      .onMove { source, destination in
        if let anchor, let edit = player.moveUpcoming(source, to: destination, at: anchor) { undo = edit }
      }
      .moveDisabled(!editMode.isEditing)
    } header: {
      Text(player.moreFavorites ? "接下来 · 还有后续收藏" : "接下来 · \(player.queue.count) 项")
    } footer: {
      if player.moreFavorites {
        Text("总数后的「+」表示到页尾再读取后续收藏。搜索和加入书单只包含已加载的音频。手动编辑后按新队列连播，不再自动翻页。")
      } else if editMode.isEditing {
        Text("拖动右侧手柄调整顺序，完成后点右上角对勾。")
      } else {
        Text("可从专辑、选集或书单加入内容。左滑可移除或安排下一项，只影响本次连播。")
      }
    }
  }

  private func current(_ entry: PlayRequest) -> some View {
    Label(entry.selection?.track.title ?? entry.title, systemImage: "waveform")
      .font(.headline).foregroundStyle(Color.forest).id(entry.id)
      .accessibilityAddTraits(.isSelected)
  }

  private func row(_ entry: PlayRequest) -> some View {
    Button {
      guard !editMode.isEditing, reader.active && reader.rules.webPlayback else { return }
      dismiss()
      reader.player.selectEntry(entry.id, startPlayback: true)
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 5) {
          Text(entry.selection?.track.title ?? entry.title).foregroundStyle(Color.ink)
          if let track = entry.selection?.track {
            Text("第 \(track.ordinal) 集 · " + entry.title).font(.caption).foregroundStyle(Color.muted)
          }
        }
        Spacer()
        if !editMode.isEditing { Image(systemName: "play.circle") }
      }.frame(minHeight: 44).contentShape(Rectangle())
    }
  }
}

struct SourcePanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let player = reader.player
    NavigationStack {
      List {
        Section {
          if let book = player.book {
            Text(book.title).font(.headline)
            LabeledContent("当前来源", value: source)
          }
        }
        Section {
          ForEach(PlaybackPreference.allCases, id: \.self) { mode in
            Button {
              dismiss()
              player.changeSource(to: mode)
            } label: {
              HStack {
                Text(mode.label)
                Spacer()
                if player.offline == nil && player.sessionPreference == mode {
                  Image(systemName: "checkmark").accessibilityLabel("当前选择")
                }
              }
            }.disabled(!reader.online)
          }
          if let version = player.timeline?.mediaVersionId, reader.downloads.allowed, let current = player.current,
            let copy = reader.downloads.books[version], copy.valid, copy.covers(current)
          {
            Button {
              dismiss()
              player.changeSource(to: nil)
            } label: {
              HStack {
                Text("本机下载")
                Spacer()
                if player.offline != nil { Image(systemName: "checkmark").accessibilityLabel("当前选择") }
              }
            }
          }
        } footer: {
          Text("从当前进度切换。选择本机下载时，连播里还没下载的单集保留原来源。自动选择会优先使用原音，必要时尝试转码。")
        }
      }
      .readerPage("切换播放来源")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }.presentationDetents([.medium, .large])
  }

  private var source: String {
    if reader.player.offline != nil { return "本机下载" }
    switch reader.player.mode {
    case .direct: return "原音直放"
    case .remux: return "重封装"
    case .transcode: return "转码播放"
    case nil: return reader.player.sessionPreference.label
    }
  }
}
