import SwiftUI

struct ChapterRow: View {
  let chapter: Chapter
  let selected: Bool

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: selected ? "waveform" : "play.circle")
        .font(.system(size: 18)).frame(width: 24)
        .foregroundStyle(selected ? Color.forest : Color.muted).accessibilityHidden(true)
      Text(chapter.title).font(.subheadline.weight(selected ? .semibold : .regular))
        .lineLimit(2).multilineTextAlignment(.leading)
        .foregroundStyle(selected ? Color.forest : Color.ink)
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
  @State private var text = ""
  @State private var reverse = false

  var body: some View {
    NavigationStack {
      if let timeline = book.timeline {
        let selected = timeline.chapter(at: position)?.id
        let chapters = matches(timeline)
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 4) {
              if chapters.isEmpty { ContentUnavailableView.search(text: text) }
              ForEach(chapters) { chapter in
                Button {
                  dismiss()
                  let point = timeline.position(at: chapter.startMs)
                  reader.play(PlayRequest(book.id, title: book.title, position: point))
                } label: {
                  ChapterRow(chapter: chapter, selected: chapter.id == selected)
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
                if let selected { withAnimation { proxy.scrollTo(selected, anchor: .center) } }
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

  private func matches(_ timeline: Timeline) -> [Chapter] {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var chapters = timeline.sections
    if !query.isEmpty {
      let ordinal = Int(query)
      chapters = chapters.enumerated().compactMap { index, chapter in
        index + 1 == ordinal || chapter.title.localizedCaseInsensitiveContains(query) ? chapter : nil
      }
    }
    if reverse { chapters.reverse() }
    return chapters
  }
}

struct TrackPicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  let timeline: Timeline
  @State private var selection: Set<ReaderID> = []
  @State private var text = ""
  @State private var range = ""
  @State private var problem: String?
  @State private var add = false

  var body: some View {
    NavigationStack {
      List {
        Section {
          HStack {
            TextField("集数或范围，如 1,5-12", text: $range).keyboardType(.numbersAndPunctuation)
            Button("选中") {
              do {
                selection.formUnion(try timeline.trackIds(from: range))
                range = ""
                problem = nil
              } catch { problem = ReaderError.message(error) }
            }.disabled(range.isEmpty).buttonStyle(.borderless)
          }
          if let problem { Text(problem).font(.footnote).foregroundStyle(Color.rust) }
        }
        Section("共 \(timeline.tracks.count) 集") {
          ForEach(visible) { track in
            let checked = selection.contains(track.id)
            Button {
              if checked { selection.remove(track.id) } else { selection.insert(track.id) }
            } label: {
              HStack {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                  .foregroundStyle(checked ? Color.forest : Color.muted)
                Text(track.title).foregroundStyle(Color.ink)
                Spacer()
                Text(ListeningTime.clock(track.durationMs)).font(.caption.monospacedDigit()).foregroundStyle(
                  Color.muted
                )
              }
            }.accessibilityAddTraits(checked ? .isSelected : [])
          }
        }
      }
      .searchable(text: $text, prompt: "搜索集名或集数")
      .safeAreaInset(edge: .bottom) {
        VStack(spacing: 8) {
          HStack {
            Text("已选 \(selection.count) 集").font(.caption).foregroundStyle(Color.muted)
            Spacer()
            if reader.rules.collectionTracks == true {
              Button("加入书单") { add = true }
            }
            if book.canPlay && reader.rules.webPlayback {
              Button("加入待播") { enqueue() }
            }
          }
          .font(.subheadline.weight(.medium)).frame(minHeight: 40)
          if book.canPlay && reader.rules.webPlayback {
            Button("按集数顺序播放") { play() }.buttonStyle(PrimaryButtonStyle())
          }
        }
        .disabled(selection.isEmpty)
        .padding(16).background(.bar)
      }
      .readerPage("选择音轨")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
          Button(selection.isEmpty ? "全选" : "清空") {
            if selection.isEmpty { selection = Set(visible.map(\.id)) } else { selection = [] }
          }
        }
      }
    }
    .sheet(isPresented: $add) {
      AddToCollection(
        members: timeline.tracks.filter { selection.contains($0.id) }.map { CollectionMember(book.id, track: $0.id) }
      )
    }
  }

  private var selected: [PlayRequest] {
    timeline.tracks.compactMap { track in
      guard selection.contains(track.id) else { return nil }
      let entry = TrackSelection(version: timeline.mediaVersionId, track: track)
      return PlayRequest(book.id, title: book.title, selection: entry)
    }
  }

  private func play() {
    let list = selected
    guard let first = list.first else { return }
    dismiss()
    reader.play(first, then: Array(list.dropFirst()))
  }

  private func enqueue() {
    let list = selected
    if reader.player.current == nil { play(); return }
    var existing = Set(reader.player.queue.map(\.id))
    if let current = reader.player.current { existing.insert(current.id) }
    let new = list.filter { existing.insert($0.id).inserted }
    reader.player.queue.append(contentsOf: new)
    reader.message = new.isEmpty ? "所选单集都已在待播列表中。" : "已加入待播，共 \(new.count) 集。"
    dismiss()
  }

  private var visible: [Track] {
    guard !text.isEmpty else { return timeline.tracks }
    return timeline.tracks.filter { $0.title.localizedCaseInsensitiveContains(text) || $0.ordinal == Int(text) }
  }
}
