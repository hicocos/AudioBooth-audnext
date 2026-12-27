import SwiftUI

struct ReadingHistoryScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  @State private var selection: Tab = .completed
  @State private var drafts: [Tab: String] = [:]
  @State private var terms: [Tab: String] = [:]
  private enum Tab: String, CaseIterable {
    case completed = "已听完"
    case active = "在听"
    case local = "本机记录"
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
        Picker("记录来源", selection: $selection) {
          ForEach(Tab.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
        }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.top, 8)
        TabView(selection: $selection) {
          ServerHistory(state: .completed, term: terms[.completed, default: ""]).tag(Tab.completed)
          ServerHistory(state: .inProgress, term: terms[.active, default: ""]).tag(Tab.active)
          DeviceHistory(term: terms[.local, default: ""]).tag(Tab.local)
        }.tabViewStyle(.page(indexDisplayMode: .never))
          .animation(motion ? .easeOut(duration: 0.2) : nil, value: selection)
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
      // A page-style TabView may keep its neighbors alive. Local-only
      // queries must never be sent by an off-screen server history page.
      if !Task.isCancelled { terms[search.tab] = search.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    .onChange(of: reader.online, initial: true) { if !reader.online { selection = .local } }
  }
}

private struct ServerHistory: View {
  let state: CatalogFilter.Listening
  let term: String
  @Environment(ReaderContext.self) private var reader
  private struct Input: Equatable {
    let filter: CatalogFilter
    let revision: Int
  }
  @State private var store = CatalogPages<Input, BookSummary>()

  var body: some View {
    let filter = CatalogFilter(
      library: reader.library.selectedLibrary,
      text: term,
      sort: term.isEmpty ? .title : .relevance,
      listening: state
    )
    let input = Input(filter: filter, revision: reader.library.changes)
    VStack(spacing: 0) {
      HStack {
        LibraryPicker()
        Spacer()
        if store.loaded { Text("本页 \(store.items.count) 本").font(.caption).foregroundStyle(Color.muted) }
      }.padding(.horizontal, 18)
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
              NavigationLink(value: ReaderRoute.book(row.item, version: row.position.mediaVersionId)) {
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
