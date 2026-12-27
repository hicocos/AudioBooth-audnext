import SwiftUI

struct DiscoverScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var kind: EntityKind?
  @State private var filter = CatalogFilter()

  var body: some View {
    VStack(spacing: 6) {
      HStack {
        Text("发现").font(.largeTitle.bold()).foregroundStyle(Color.ink)
        Spacer()
        LibraryPicker()
        SearchLink()
      }
      .padding(.horizontal, 20).padding(.top, 12)
      Picker("浏览方式", selection: $kind) {
        Text("书库").tag(EntityKind?.none)
        ForEach(EntityKind.allCases, id: \.self) { kind in Text(kind.label).tag(Optional(kind)) }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 20).padding(.vertical, 6)
      if let kind {
        EntityResults(kind: kind, library: reader.library.selectedLibrary, query: "")
      } else {
        CatalogResults(filter: $filter)
      }
    }
    .onChange(of: reader.library.selectedLibrary, initial: true) { _, library in filter.library = library }
    .toolbar(.hidden, for: .navigationBar)
    .background(Color.paper.ignoresSafeArea())
  }
}

struct SearchScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var text = ""
  @State private var query = ""
  @State private var kind: EntityKind?
  @State private var filter = CatalogFilter(sort: .relevance)

  var body: some View {
    VStack(spacing: 10) {
      Picker("搜索范围", selection: $kind) {
        Text("书目").tag(EntityKind?.none)
        ForEach(EntityKind.allCases, id: \.self) { item in Text(item.label).tag(Optional(item)) }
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
      } else if query.isEmpty {
        ContentUnavailableView(
          "搜索书库",
          systemImage: "magnifyingglass",
          description: Text("输入书名、作者、演播者或系列名称，也可以粘贴书籍分享链接。")
        )
      } else if let kind {
        EntityResults(kind: kind, library: reader.library.selectedLibrary, query: query)
      } else {
        CatalogResults(filter: $filter)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .readerPage("搜索")
    .toolbar { ToolbarItem(placement: .topBarTrailing) { LibraryPicker() } }
    .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索\(kind?.label ?? "书目")")
    .autocorrectionDisabled()
    .onChange(of: reader.library.selectedLibrary, initial: true) { _, library in filter.library = library }
    .task(id: text) {
      let newText = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !newText.isEmpty {
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      }
      query = newText
      filter.text = query.contains("://") ? "" : query
    }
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
  @State private var store = PageStore<DiscoveryEntity>()
  let kind: EntityKind
  let library: ReaderID?
  let query: String

  var body: some View {
    let term = Query(kind: kind, library: library, text: query)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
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
        PageFooter(store: store, empty: "没有找到相关\(kind.label)") { more in await load(more: more) }
      }.padding(.horizontal, 20)
    }
    .scrollDismissesKeyboard(.interactively)
    .task(id: term) { await load(reset: true) }
    .refreshable { await load() }
  }

  private func load(reset: Bool = false, more: Bool = false) async {
    await store.load(more: more, reset: reset) { cursor in
      try await reader.api.entities(kind, library: library, text: query, cursor: cursor)
    }
  }
}
