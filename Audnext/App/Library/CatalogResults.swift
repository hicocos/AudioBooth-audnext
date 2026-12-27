import SwiftUI

struct CatalogResults: View {
  @Environment(ReaderContext.self) private var reader
  @Binding var filter: CatalogFilter
  @State private var store = PageStore<BookSummary>()
  @State private var grid = true
  @State private var requesting = false

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 13) {
        HStack(spacing: 16) {
          Menu {
            Picker("排序", selection: $filter.sort) {
              ForEach(availableSorts, id: \.self) { item in Text(item.label).tag(item) }
            }
          } label: {
            Label(filter.sort.label, systemImage: "arrow.up.arrow.down")
          }
          Menu {
            Picker("收听状态", selection: $filter.listening) {
              ForEach(CatalogFilter.Listening.allCases, id: \.self) { item in Text(item.label).tag(item) }
            }
          } label: {
            Label(filter.listening.label, systemImage: "line.3.horizontal.decrease.circle")
          }
          Spacer()
          SymbolButton(grid ? "列表视图" : "封面视图", grid ? "list.bullet" : "square.grid.2x2") {
            grid.toggle()
          }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Color.muted)
        BookResults(books: store.items, grid: grid)
        PageFooter(store: store, empty: "没有符合条件的书") { more in await load(more: more) }
        if reader.rules.bookRequests == true, reader.online, !filter.text.isEmpty,
          store.loaded, store.problem == nil, store.items.isEmpty
        {
          Button("向站点求书", systemImage: "book.badge.plus") { requesting = true }
            .buttonStyle(.bordered)
        }
      }.padding(.horizontal, 20).padding(.bottom, 24)
    }
    .scrollDismissesKeyboard(.interactively)
    .sheet(isPresented: $requesting) { FeedbackComposer(request: filter.text) }
    .task(id: filter) { await load(reset: true) }
    .refreshable { await load() }
  }

  private var availableSorts: [CatalogFilter.Sort] {
    var options: [CatalogFilter.Sort] = [.title]
    if !filter.text.isEmpty { options.append(.relevance) }
    if reader.rules.recentItemSort == true { options.append(.recent) }
    if filter.kind == .series { options.append(.volume) }
    return options
  }

  private func load(reset: Bool = false, more: Bool = false) async {
    let query = filter
    await store.load(more: more, reset: reset) { cursor in
      try await reader.api.books(query, cursor: cursor)
    }
  }
}

struct BookResults: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  let books: [BookSummary]
  let grid: Bool

  var body: some View {
    if grid {
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 145 : 98, maximum: 190), spacing: 15)],
        alignment: .leading,
        spacing: 20
      ) {
        ForEach(books) { book in
          BookTile(book: book)
            .frame(maxHeight: .infinity, alignment: .top)
        }
      }
    } else {
      ForEach(books) { book in
        let playable = reader.rules.webPlayback && book.availability == "available" && book.card?.hasAudio != false
        BookRow(
          item: book.id,
          title: book.title,
          subtitle: subtitle(book),
          cover: book.cover,
          time: book.card?.progressMs,
          duration: book.durationMs,
          playable: playable
        )
        .contextMenu { BookActions(book: book) }
      }
    }
  }

  private func subtitle(_ book: BookSummary) -> String {
    var text = [book.author]
    if let volume = book.card?.seriesVolume { text.insert("第 \(volume) 卷", at: 0) }
    if book.card?.completed == true { text.append("已听完") }
    if book.availability != "available" { text.append("暂不可用") }
    return text.joined(separator: " · ")
  }
}
