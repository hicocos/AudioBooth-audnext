import SwiftUI

struct ReadingHistoryScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var selection: Tab
  @State private var drafts: [Tab: String] = [:]
  @State private var terms: [Tab: String] = [:]
  private enum Tab: Hashable { case unfinished, completed, local }
  init(completed: Bool = false) {
    let first: Tab = completed ? .completed : .unfinished
    _selection = State(initialValue: first)
  }
  private struct Search: Equatable {
    let tab: Tab
    let text: String
  }

  var body: some View {
    let tab = reader.online ? selection : .local
    let search = Search(tab: tab, text: drafts[tab, default: ""])
    VStack(spacing: 8) {
      if reader.online {
        Picker("收听状态", selection: $selection) {
          Text("未听完").tag(Tab.unfinished)
          Text("已听完").tag(Tab.completed)
        }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.top, 8)
        ServerHistory(selection: $selection, terms: terms)
      } else {
        Label("当前离线 · 只显示这台 iPhone 的记录", systemImage: "wifi.slash")
          .font(.footnote).foregroundStyle(Color.muted).padding(.top, 10)
        DeviceHistory(term: terms[.local, default: ""])
      }
    }
    .readerPage("收听历史")
    .searchable(
      text: Binding(get: { drafts[tab, default: ""] }, set: { drafts[tab] = $0 }),
      prompt: tab == .local ? "搜索本机书名或章节" : "搜索书名、作者或演播者"
    )
    .toolbar { NavigationLink("足迹日历", value: ReaderRoute.localHistory) }
    .task(id: search) {
      if !search.text.isEmpty {
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      }
      // Each list keeps its own query. Never send a local-only search
      // when returning to the online history.
      if !Task.isCancelled { terms[search.tab] = search.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
  }

  /// Keep the library picker and count stationary. Only the results scroll
  /// and switch. Detaching the online view also drops both sets of results.
  private struct ServerHistory: View {
    @Environment(ReaderContext.self) private var reader
    @Environment(\.readerMotion) private var motion
    @Binding var selection: Tab
    let terms: [Tab: String]
    @State private var visited: Set<Tab> = []
    @State private var unfinished = CatalogPages<Input, BookSummary>()
    @State private var completed = CatalogPages<Input, BookSummary>()
    private struct Input: Equatable {
      let filter: CatalogFilter
      let revision: Int
    }

    var body: some View {
      let current = selection == .completed ? completed : unfinished
      VStack(spacing: 0) {
        HStack {
          LibraryPicker()
          Spacer()
          if current.loaded {
            Text("本页 \(current.items.count) 本").font(.caption).foregroundStyle(Color.muted)
              .fixedSize(horizontal: true, vertical: false)
          }
        }.padding(.horizontal, 18)
        GeometryReader { proxy in
          let width = proxy.size.width
          ZStack {
            page(.unfinished, store: unfinished, offset: -width)
            page(.completed, store: completed, offset: width)
          }
          .frame(width: width, height: proxy.size.height)
          .clipped()
          .animation(motion ? .easeOut(duration: 0.2) : nil, value: selection)
        }
      }
      .contentShape(Rectangle())
      .simultaneousGesture(
        DragGesture(minimumDistance: 30).onEnded { value in
          let delta = value.translation
          guard value.startLocation.x > 24, abs(delta.width) > max(52, 1.8 * abs(delta.height)) else { return }
          selection = delta.width < 0 ? .completed : .unfinished
        }
      )
      .onChange(of: selection, initial: true) { _, value in visited.insert(value) }
    }

    @ViewBuilder private func page(_ tab: Tab, store: CatalogPages<Input, BookSummary>, offset: CGFloat) -> some View {
      let visible = selection == tab
      if visited.contains(tab) || visible {
        let term = terms[tab, default: ""]
        let filter = CatalogFilter(
          library: reader.library.selectedLibrary,
          text: term,
          sort: term.isEmpty ? .title : .relevance,
          listening: tab == .completed ? .completed : .inProgress
        )
        let input = Input(filter: filter, revision: reader.library.changes)
        CatalogViewport(
          store: store,
          query: input,
          empty: "暂无匹配的收听记录",
          load: { move in
            await store.load(input, move: move) { cursor, numbered in
              try await reader.api.books(filter, cursor: cursor, numbered: numbered)
            }
          }
        ) {
          BookResults(books: store.items, grid: false)
        }
        .offset(x: visible ? 0 : offset)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
      }
    }
  }
}

struct DeviceHistory: View {
  let term: String
  @Environment(ReaderContext.self) private var reader
  @State private var entries: [DayReading]?
  private struct Input: Equatable {
    let revision: Int
    let term: String
  }

  var body: some View {
    let input = Input(revision: reader.journal.historyRevision, term: term)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        if let issue = reader.journal.problem { StatusLine(issue) }
        if let entries {
          if entries.isEmpty {
            ContentUnavailableView("暂无匹配的本机记录", systemImage: "clock")
          } else {
            Text("每本书显示最近一次在本机听到的位置。").font(.caption).foregroundStyle(Color.muted)
          }
          ForEach(entries) { row in
            HStack(spacing: 12) {
              let local = reader.downloads.localMatch(
                PlayRequest(row.item, title: row.title, download: row.position.mediaVersionId)
              )
              NavigationLink(
                value: ReaderRoute.book(
                  row.item,
                  version: reader.online ? nil : row.position.mediaVersionId,
                  preview:
                    AlbumPreview(
                      id: row.item,
                      title: row.title,
                      version: row.position.mediaVersionId,
                      cover: row.cover,
                      position: row.position.bookMs
                    )
                )
              ) {
                HStack(spacing: 12) {
                  BookArtwork(cover: row.cover, title: row.title, radius: 10).frame(width: 58, height: 70)
                  VStack(alignment: .leading, spacing: 6) {
                    Text(row.title).font(.headline).lineLimit(2)
                    if let chapter = row.chapter { Text(chapter).font(.subheadline).lineLimit(1) }
                    Text(
                      row.date.formatted(date: .abbreviated, time: .omitted) + " · "
                        + ListeningTime.clock(row.position.bookMs)
                    )
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                  }
                  Spacer(minLength: 0)
                }.contentShape(Rectangle()).multilineTextAlignment(.leading)
              }.buttonStyle(.plain).disabled(!reader.online && local == nil)
              JournalPlayButton(item: row.item, title: row.title, point: row.position)
            }
          }
        } else {
          ProgressView().frame(maxWidth: .infinity)
        }
      }.padding(18)
    }
    .task(id: input) {
      await reader.journal.prepare()
      guard let values = try? await ListeningJournal.latest(reader.journal.days, query: term), !Task.isCancelled else {
        return
      }
      entries = values
    }
    .refreshable { reader.player.checkpoint() }
  }
}
