import SwiftUI

struct SearchScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var text = ""
  @State private var query = ""
  @State private var kind: EntityKind?
  @State private var filter = CatalogFilter()

  var body: some View {
    VStack(spacing: 10) {
      Picker("搜索范围", selection: $kind) {
        Text("书目").tag(EntityKind?.none)
        ForEach([EntityKind.authors, .narrators], id: \.self) { item in Text(item.label).tag(Optional(item)) }
      }
      .pickerStyle(.segmented).padding(.horizontal, 20)
      if let link = BookLink(query) {
        if link.origin == reader.site.origin {
          NavigationLink(value: ReaderRoute.shared(link)) {
            HStack {
              Label("打开分享的书籍", systemImage: "book")
              Spacer()
              if let ms = link.atMs { Text(ListeningTime.clock(ms)).font(.caption.monospacedDigit()) }
              Image(systemName: "chevron.right")
            }
            .readerCard()
          }.padding(20)
        } else {
          StatusLine("这本书来自 \(link.origin.value)，请先在对应的站点登录。").padding(20)
        }
      } else if query.contains("://") {
        StatusLine("无法识别这个链接。请粘贴完整的 Audnext 书籍分享链接。").padding(20)
      } else if let kind {
        EntityResults(kind: kind, library: reader.library.selectedLibrary, query: query)
      } else {
        CatalogResults(filter: $filter, rememberSort: true)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .readerPage("找书")
    .toolbar { ToolbarItem(placement: .topBarTrailing) { LibraryPicker() } }
    .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索书名、作者或演播者")
    .autocorrectionDisabled()
    .onChange(of: reader.library.selectedLibrary, initial: true) { _, library in filter.library = library }
    .onChange(of: reader.rules.recentItemSort, initial: true) {
      if query.isEmpty {
        filter.sort = browseSort
      } else if reader.rules.recentItemSort != true && filter.sort == .recent {
        filter.sort = .relevance
      }
    }
    .task(id: text) {
      let newText = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !newText.isEmpty {
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      }
      guard !Task.isCancelled, query != newText else { return }
      if newText.isEmpty { filter.sort = browseSort } else if query.isEmpty { filter.sort = .relevance }
      query = newText
      filter.text = query.contains("://") ? "" : query
    }
  }
  private var browseSort: CatalogFilter.Sort {
    reader.rules.recentItemSort == true ? reader.settings.browseSort : .title
  }
}

struct CatalogScreen: View {
  let title: String
  @State private var filter: CatalogFilter

  init(title: String, initial: CatalogFilter) {
    self.title = title
    _filter = State(initialValue: initial)
  }

  var body: some View {
    CatalogResults(filter: $filter)
      .readerPage(title)
      .toolbar { ToolbarItem(placement: .topBarTrailing) { SearchLink() } }
  }
}

private struct EntityResults: View {
  private struct Query: Hashable {
    let kind: EntityKind
    let library: ReaderID?
    let text: String
  }
  @Environment(ReaderContext.self) private var reader
  @State private var store = CatalogPages<Query, DiscoveryEntity>()
  let kind: EntityKind
  let library: ReaderID?
  let query: String

  var body: some View {
    let term = Query(kind: kind, library: library, text: query)
    CatalogViewport(store: store, query: term, empty: "没有找到相关\(kind.label)", load: load) {
      ForEach(store.items) { entity in
        let filter = CatalogFilter(
          library: library,
          sort: kind == .series ? .volume : .title,
          entity: entity.id,
          kind: kind
        )
        NavigationLink(value: ReaderRoute.catalog(entity.name, filter)) {
          HStack(spacing: 14) {
            Text(String(entity.name.prefix(1))).font(.headline).foregroundStyle(Color.forest)
              .frame(width: 47, height: 47)
              .background(Color.foam, in: RoundedRectangle(cornerRadius: kind == .series ? 12 : 24))
            Text(entity.name).font(.body.weight(.medium)).foregroundStyle(Color.ink)
            Spacer()
            Text("\(entity.itemCount) 本").font(.subheadline).foregroundStyle(Color.muted)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
          }.padding(.vertical, 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        Divider().padding(.leading, 61)
      }
    }
  }

  private func load(_ move: PageMove) async {
    let term = Query(kind: kind, library: library, text: query)
    await store.load(term, move: move) { cursor, numbered in
      try await reader.api.entities(
        term.kind,
        library: term.library,
        text: term.text,
        cursor: cursor,
        numbered: numbered
      )
    }
  }
}
