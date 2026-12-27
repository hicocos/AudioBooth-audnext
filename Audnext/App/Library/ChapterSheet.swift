import SwiftUI

struct ChapterRow: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  let book: BookDetail
  let chapter: Chapter
  let number: Int
  let progress: Int64

  var body: some View {
    let player = reader.player
    let same = book.id == player.book?.id && book.mediaVersionId == player.timeline?.mediaVersionId
    let selected =
      same ? player.chapter?.id == chapter.id : progress > 0 && book.timeline?.chapter(at: progress)?.id == chapter.id
    let playing = selected && same && player.state == .playing
    let ms = selected && same ? player.clockMs : progress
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
      Text(ListeningTime.clock(chapter.durationMs))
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
  let book: BookDetail
  let position: Int64
  @Environment(\.readerMotion) private var motion
  @State private var text = ""
  @State private var reverse = false

  var body: some View {
    NavigationStack {
      if let timeline = book.timeline {
        let same =
          reader.player.book?.id == book.id && reader.player.timeline?.mediaVersionId == timeline.mediaVersionId
        let selected = same ? reader.player.chapter?.id : timeline.chapter(at: position)?.id
        let chapters = matches(timeline)
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 4) {
              if chapters.isEmpty { ContentUnavailableView.search(text: text) }
              ForEach(chapters, id: \.self) { index in
                let chapter = timeline.sections[index]
                Button {
                  dismiss()
                  let point = timeline.position(at: chapter.startMs)
                  let local = reader.online ? nil : timeline.mediaVersionId
                  reader.play(
                    PlayRequest(book.id, title: book.title, position: point, download: local, fromDirectory: true)
                  )
                } label: {
                  ChapterRow(book: book, chapter: chapter, number: index + 1, progress: position)
                }
                .buttonStyle(.plain)
                .disabled(!book.canPlay || !reader.rules.webPlayback)
                .id(chapter.id)
              }
            }.padding(.horizontal, 15).padding(.bottom, 20)
          }
          .scrollDismissesKeyboard(.interactively)
          .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "章节名或集数")
          .task { if let selected { proxy.scrollTo(selected, anchor: .center) } }
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItemGroup(placement: .topBarTrailing) {
              Button {
                reverse.toggle()
              } label: {
                Image(systemName: "arrow.up.arrow.down")
              }
              .accessibilityLabel(reverse ? "正序" : "倒序")
              Button {
                if let selected { withAnimation(motion ? .default : nil) { proxy.scrollTo(selected, anchor: .center) } }
              } label: {
                Image(systemName: "scope")
              }
              .accessibilityLabel("定位当前章节").disabled(!text.isEmpty || selected == nil)
            }
          }
          .readerPage("目录 · \(timeline.sections.count) 集")
        }
      }
    }
    .presentationDetents([.large])
  }

  private func matches(_ timeline: Timeline) -> [Int] {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let ordinal = Int(query)
    var indices = timeline.sections.indices.filter { i in
      query.isEmpty || i + 1 == ordinal || timeline.sections[i].title.localizedStandardContains(query)
    }
    if reverse { indices.reverse() }
    return indices
  }
}

struct TrackPicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  let timeline: Timeline
  var destination: BookCollection?
  var completed: (() -> Void)?
  @State private var selection: Set<ReaderID> = []
  @State private var text = ""
  @State private var problem: String?
  @State private var add = false
  @State private var saving = false

  var body: some View {
    let shown = timeline.matchingTracks(text)
    let matching = Set(shown.map(\.id))
    let checked = matching.isSubset(of: selection)
    NavigationStack {
      List {
        if let problem { StatusLine(problem) }
        if let destination {
          Section {
            Text(book.title).font(.headline)
            Button("整本加入「\(destination.title)」", systemImage: "books.vertical") {
              Task { await join(destination, members: [CollectionMember(book.id)]) }
            }.disabled(destination.missing([CollectionMember(book.id)]).isEmpty)
          }
        }
        if destination == nil || reader.rules.collectionTracks == true {
          Section {
            if shown.isEmpty {
              ContentUnavailableView("没有匹配的单集", systemImage: "magnifyingglass", description: Text("输入标题或集数，例如 1,5-12。"))
            }
            ForEach(shown) { track in
              row(track)
            }
          } header: {
            HStack {
              Text("\(shown.count) 集")
              Spacer()
              Button(checked && !matching.isEmpty ? "取消全选结果" : "全选结果") {
                if checked { selection.subtract(matching) } else { selection.formUnion(matching) }
              }.disabled(matching.isEmpty)
            }
          }
        }
      }
      .searchable(text: $text, prompt: "集名、集数或范围，例如 5-12")
      .safeAreaInset(edge: .bottom) {
        if destination == nil || reader.rules.collectionTracks == true {
          actions.padding(16).background(.bar)
        }
      }
      .disabled(saving)
      .readerPage("选择音轨")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(saving) }
        ToolbarItem(placement: .topBarTrailing) {
          Button("清空") { selection.removeAll() }.disabled(selection.isEmpty || saving)
        }
      }
    }
    .interactiveDismissDisabled(saving)
    .sheet(isPresented: $add) { AddToCollection(members: members) }
  }

  private func row(_ track: Track) -> some View {
    let selected = selection.contains(track.id)
    let included = destination?.missing([CollectionMember(book.id, track: track.id)]).isEmpty == true
    return Button {
      if selected { selection.remove(track.id) } else { selection.insert(track.id) }
    } label: {
      HStack {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Color.forest : Color.muted)
        Text("\(track.ordinal)").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
        Text(track.title).foregroundStyle(Color.ink).lineLimit(2)
        Spacer()
        Text(included ? "已加入" : ListeningTime.clock(track.durationMs)).font(.caption.monospacedDigit()).foregroundStyle(
          Color.muted
        )
      }
    }.accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var members: [CollectionMember] {
    timeline.tracks.filter { selection.contains($0.id) }.map { CollectionMember(book.id, track: $0.id) }
  }

  private var actions: some View {
    VStack(spacing: 8) {
      HStack {
        Text("已选 \(selection.count) 集").font(.caption).foregroundStyle(Color.muted)
        Spacer()
        if saving {
          ProgressView()
        } else if let destination {
          Button("加入当前书单") { Task { await join(destination, members: members) } }
            .disabled(destination.missing(members).isEmpty)
        } else if reader.rules.collectionTracks == true {
          Button("加入书单") { add = true }.disabled(selection.isEmpty)
        }
      }.font(.subheadline.weight(.medium)).frame(minHeight: 40)
      if destination == nil && book.canPlay && reader.rules.webPlayback {
        Button("按集数顺序播放") { play() }.buttonStyle(PrimaryButtonStyle()).disabled(selection.isEmpty)
      }
    }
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

  private func play() {
    let requests = timeline.tracks.compactMap { track -> PlayRequest? in
      guard selection.contains(track.id) else { return nil }
      return PlayRequest(
        book.id,
        title: book.title,
        selection: TrackSelection(version: timeline.mediaVersionId, track: track)
      )
    }
    guard let first = requests.first else { return }
    dismiss()
    reader.play(first, then: Array(requests.dropFirst()))
  }
}
