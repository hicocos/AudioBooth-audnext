import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CaptionScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var document: CaptionFile?
  @State private var proposal: CaptionFile?
  @State private var picking: CaptionScope?
  @State private var importing = false
  @State private var busy = false
  @State private var removing = false
  @State private var problem: String?
  @State private var calibrating = false
  @State private var bookmark: CaptionBookmark?
  @Environment(\.scenePhase) private var phase
  @State private var previousIdleSetting: Bool?

  private var awake: Bool {
    phase == .active && reader.active && reader.settings.captionAwake && document != nil
      && reader.player.state == .playing && !calibrating && !importing && !busy && proposal == nil && bookmark == nil
  }

  private func keepAwake(_ enabled: Bool) {
    if enabled, previousIdleSetting == nil {
      previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
      UIApplication.shared.isIdleTimerDisabled = true
    } else if !enabled, let previousIdleSetting {
      UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
      self.previousIdleSetting = nil
    }
  }

  private var source: CaptionScope? {
    let player = reader.player
    guard let book = player.book, let timeline = player.timeline else { return nil }
    let separate = timeline.tracks.count > 1 && reader.settings.singleCaptions(timeline.mediaVersionId)
    return CaptionScope(
      book: book.id,
      timeline: timeline,
      singleAt: separate ? player.track?.offsetMs : nil
    )
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 12) {
        if let scope = source {
          options(scope)
          if let problem { StatusLine(problem).padding(.horizontal) }
          if busy {
            ProgressView().frame(maxHeight: .infinity)
          } else if let document, document.scope == scope {
            CaptionViewer(document: document, addNote: { bookmark = $0 }).id(scope)
          } else {
            ContentUnavailableView {
              Label("选择本机字幕", systemImage: "captions.bubble")
            } description: {
              Text("支持 4 MB 以内的 SRT、VTT、LRC 文件。只在本机保留当前账号与音频版本对应的字幕。")
            } actions: {
              Button("导入字幕") { choose(scope) }.buttonStyle(.borderedProminent)
            }
          }
          transport
        } else {
          ContentUnavailableView("请先开始收听", systemImage: "headphones")
        }
      }
      .readerPage("字幕跟读")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
          if let scope = source {
            Menu {
              CaptionPreferences()
              Divider()
              Button("导入字幕", systemImage: "doc.badge.plus") { choose(scope) }
              if document?.scope == scope {
                Button("校准时间", systemImage: "clock") { calibrating = true }
                Button("移除本机字幕", systemImage: "trash", role: .destructive) { removing = true }
              }
            } label: {
              Image(systemName: "ellipsis.circle")
            }.accessibilityLabel("管理字幕").disabled(busy)
          }
        }
      }
      .onChange(of: awake, initial: true) { _, value in keepAwake(value) }
      .onDisappear { keepAwake(false) }
      .task(id: source) { await reload() }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
        guard case .success(let url) = result, let picking else { self.picking = nil; return }
        self.picking = nil
        Task { await inspect(url, expected: picking) }
      }
      .sheet(item: $bookmark) { captured in
        BookmarkEditor(book: captured.book, draft: captured.draft) {}
      }
      .sheet(isPresented: $calibrating) {
        if let document {
          CaptionAdjustment(document: document) { value in Task { await save(value) } }
        }
      }
      .confirmationDialog(
        "使用此字幕？",
        isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } }),
        titleVisibility: .visible,
        presenting: proposal
      ) { parsed in
        Button("保存到本机") { Task { await save(parsed) } }
      } message: { parsed in
        Text(
          "\(parsed.filename) · \(parsed.lines.count) 行\n\(parsed.lines.first?.text.prefix(110) ?? "")\n将替换所选范围内原有的字幕副本。"
        )
      }
      .confirmationDialog("移除当前范围的本机字幕？", isPresented: $removing, titleVisibility: .visible) {
        if let scope = document?.scope { Button("移除", role: .destructive) { Task { await remove(scope) } } }
      }
    }
  }

  private func options(_ scope: CaptionScope) -> some View {
    VStack(spacing: 9) {
      if (reader.player.timeline?.tracks.count ?? 0) > 1 {
        Picker(
          "字幕范围",
          selection: Binding(
            get: { scope.track != nil },
            set: { reader.settings.setSingleCaptions($0, version: scope.version) }
          )
        ) {
          Text("整本书").tag(false)
          Text("当前音轨").tag(true)
        }.pickerStyle(.segmented).disabled(busy)
      }
      if let document, document.scope == scope {
        HStack {
          Text(document.filename).font(.caption).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("校时 \(document.shift) ms") { calibrating = true }.font(.caption.monospacedDigit())
        }.foregroundStyle(Color.muted)
      }
    }.padding(.horizontal, 18)
  }

  private var transport: some View {
    let player = reader.player
    return HStack {
      Text(ListeningTime.clock(player.clockMs)).font(.subheadline.monospacedDigit())
      Spacer()
      SymbolButton("后退", "gobackward") { player.userSeek(player.positionMs - player.backStep) }
      SymbolButton(player.wantsPlayback ? "暂停" : "播放", player.wantsPlayback ? "pause.fill" : "play.fill") {
        player.toggle()
      }
      SymbolButton("前进", "goforward") { player.userSeek(player.positionMs + player.seekStep) }
    }.padding(.horizontal, 18).padding(.vertical, 6).background(.bar)
  }

  private func choose(_ scope: CaptionScope) {
    picking = scope
    importing = true
  }

  private func reload() async {
    document = nil
    proposal = nil
    problem = nil
    calibrating = false
    removing = false
    guard let scope = source else { return }
    busy = true
    defer { if source == scope { busy = false } }
    do {
      let value = try await reader.captions.read(scope)
      if !Task.isCancelled && scope == source { document = value }
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }

  private func inspect(_ url: URL, expected: CaptionScope) async {
    guard source == expected else { problem = "已切换音频，请重新选择字幕。"; return }
    busy = true
    defer { if source == expected { busy = false } }
    do {
      let value = try await reader.captions.open(url, scope: expected)
      guard source == expected else { problem = "已切换音频，请重新选择字幕。"; return }
      problem = nil
      proposal = value
    } catch { problem = ReaderError.message(error) }
  }

  private func save(_ value: CaptionFile) async {
    guard value.scope == source, reader.active else { return }
    do {
      try await reader.captions.save(value)
      if source == value.scope { document = value; problem = nil }
    } catch { problem = ReaderError.message(error) }
  }

  private func remove(_ scope: CaptionScope) async {
    do {
      try await reader.captions.remove(scope)
      if source == scope { document = nil; problem = nil }
    } catch { problem = ReaderError.message(error) }
  }
}

private struct CaptionViewer: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  let document: CaptionFile
  let addNote: (CaptionBookmark) -> Void
  @State private var following = true
  @State private var query = ""
  @State private var results: [CaptionLine]?
  @State private var searching = false

  @State private var location: CaptionFile.Location?
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
  private func lineId(_ index: Int?) -> Int64? {
    guard let index, document.lines.indices.contains(index) else { return nil }
    return document.lines[index].id
  }
  private var highlighted: Int64? { lineId(location?.selected) }
  private var nearby: Int64? { lineId(location?.nearby) }
  @State private var locateAfterSearch: Int64?
  @State private var loopProblem: String?

  var body: some View {
    ScrollViewReader { proxy in
      VStack(spacing: 4) {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
          TextField("搜索字幕", text: $query).autocorrectionDisabled()
          if !query.isEmpty {
            Button("清空", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
          }
          Button(following ? "跟读中" : "定位", systemImage: "scope") {
            following = true
            if !query.isEmpty {
              locateAfterSearch = nearby
              query = ""
            } else if let nearby {
              proxy.scrollTo(nearby, anchor: .center)
            }
          }.font(.subheadline).disabled(nearby == nil)
        }.padding(.horizontal, 18).frame(minHeight: 40)
        let active = highlighted
        if let loop = reader.player.loop {
          HStack {
            Label(loop.label, systemImage: "repeat")
            Spacer()
            Button("结束复听") { reader.player.loop = nil }
          }.font(.subheadline).padding(.horizontal, 18).frame(minHeight: 44)
        }
        if let loopProblem { StatusLine(loopProblem).padding(.horizontal) }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 5) {
            if let results, results.isEmpty && !searching { ContentUnavailableView.search(text: query) }
            ForEach(results ?? document.lines) { line in
              row(line, selected: active == line.id).id(line.id)
            }
          }.padding(.horizontal, 16).padding(.vertical, 28)
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollIndicators(.visible)
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in following = false })
        .onChange(of: active, initial: true) { _, value in
          guard following, query.isEmpty, let value else { return }
          withAnimation(motion ? .easeInOut(duration: 0.18) : nil) { proxy.scrollTo(value, anchor: .center) }
        }
      }
      .background { CaptionClock(document: document, location: $location) }
      .onChange(of: results == nil) { _, cleared in
        if cleared, let target = locateAfterSearch {
          locateAfterSearch = nil
          proxy.scrollTo(target, anchor: .center)
        }
      }
      .task(id: query) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty {
          results = nil
          searching = false
          if let target = locateAfterSearch {
            await Task.yield()
            guard !Task.isCancelled, locateAfterSearch != nil else { return }
            locateAfterSearch = nil
            proxy.scrollTo(target, anchor: .center)
          }
          return
        }
        following = false
        searching = true
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        let matches = await Self.search(document.lines, word: term)
        guard !Task.isCancelled else { return }
        results = matches
        searching = false
        if let first = matches.first { proxy.scrollTo(first.id, anchor: .top) }
      }
    }
  }

  private nonisolated static func search(_ lines: [CaptionLine], word: String) async -> [CaptionLine] {
    lines.filter { !Task.isCancelled && $0.text.localizedStandardContains(word) }
  }

  private func row(_ line: CaptionLine, selected: Bool) -> some View {
    let position = document.start(line)
    let range = reader.player.range
    let reachable =
      position >= range.lowerBound && position < range.upperBound && line.end + document.shift > document.scope.lower
      && line.start + document.shift < document.scope.upper
    return Button {
      guard document.scope.version == reader.player.timeline?.mediaVersionId,
        document.scope.book == reader.player.book?.id, reachable
      else { return }
      following = true
      if !query.isEmpty { locateAfterSearch = line.id }
      query = ""
      reader.player.userSeek(position)
      if !reader.player.wantsPlayback { reader.player.resume() }
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        Text(ListeningTime.clock(position)).font(.caption2.monospacedDigit()).foregroundStyle(Color.muted)
        Text(line.text)
          .font(.system(size: CGFloat(reader.settings.captionSize) * scale, weight: selected ? .semibold : .regular))
          .multilineTextAlignment(.leading)
          .foregroundStyle(selected ? Color.forest : Color.ink).lineSpacing(4)
      }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.foam : .clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!reachable)
      .contextMenu {
        if reachable, let scope = reader.player.repeatScope {
          let end = min(scope.bounds.upperBound, document.scope.upper, line.end + document.shift)
          if end - position >= ListeningLoop.minimum {
            ForEach([3, 5, 0], id: \.self) { count in
              Button(count > 0 ? "本句复听 \(count) 遍" : "循环本句", systemImage: "repeat") {
                do {
                  try reader.player.startLoop(from: position, to: end, count: count, for: scope)
                  loopProblem = nil
                  following = true
                  locateAfterSearch = query.isEmpty ? nil : line.id
                  query = ""
                } catch { loopProblem = ReaderError.message(error) }
              }
            }
          }
        }
        if reachable {
          Button("为本句添加书签", systemImage: "bookmark") {
            guard let book = reader.player.book else { return }
            do {
              let capture = try CaptionBookmark(line, document: document, book: book, range: reader.player.range)
              loopProblem = nil
              addNote(capture)
            } catch { loopProblem = ReaderError.message(error) }
          }
        }
        Button("复制本句", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.text }
      }
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct CaptionAdjustment: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let document: CaptionFile
  let save: (CaptionFile) -> Void
  @State private var offset: Int64

  init(document: CaptionFile, save: @escaping (CaptionFile) -> Void) {
    self.document = document
    self.save = save
    _offset = State(initialValue: document.shift)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          LabeledContent("字幕偏移", value: "\(offset) 毫秒")
          HStack {
            Button("提前 0.1 秒") { offset -= 100 }
            Spacer()
            Button("延后 0.1 秒") { offset += 100 }
          }.buttonStyle(.borderless)
          HStack {
            Button("提前 1 秒") { offset -= 1000 }
            Spacer()
            Button("延后 1 秒") { offset += 1000 }
          }.buttonStyle(.borderless)
          Button("恢复原时间") { offset = 0 }
        } footer: {
          Text("声音比字幕早时，选择提前。校时不会改变音频进度。")
        }
        if let first = document.lines.first {
          Button("让第一句对齐当前播放位置") { offset = reader.player.displayedMs - first.start }
        }
        if !document.allows(offset) { StatusLine("此偏移会让全部字幕超出音频范围。") }
      }.readerPage("校准字幕")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              var result = document
              result.shift = offset
              save(result)
              dismiss()
            }.disabled(!document.allows(offset))
          }
        }
    }.presentationDetents([.medium, .large])
  }
}

/// Observe the media clock in a tiny child, invalidating the long scroll
/// view only when the highlighted line or nearby search anchor changes.
private struct CaptionClock: View {
  @Environment(ReaderContext.self) private var reader
  let document: CaptionFile
  @Binding var location: CaptionFile.Location?

  var body: some View {
    Color.clear
      .onChange(of: document.location(at: reader.player.displayedMs), initial: true) { _, next in
        location = next
      }
      .allowsHitTesting(false)
  }
}

struct CaptionPreferences: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    @Bindable var settings = reader.settings
    Picker("字幕字号", selection: $settings.captionSize) {
      ForEach(ReaderSettings.captionSizes, id: \.self) { size in
        Text(size == 19 ? "19 · 默认" : String(size)).tag(size)
      }
    }
    Toggle("跟读时保持亮屏", isOn: $settings.captionAwake)
  }
}
