import SwiftUI

struct SearchScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var text = ""
  @State private var query = ""
  @State private var localText = ""
  @State private var localQuery = ""
  @State private var scope: Scope = .books
  @State private var filter = CatalogFilter()
  @State private var searching = false

  private enum Scope: String, CaseIterable {
    case books = "书目"
    case authors = "作者"
    case narrators = "演播者"
    case local = "本机"
  }

  private struct Input: Equatable {
    let local: Bool
    let text: String
  }
  private var localOnly: Bool { !reader.online || scope == .local }
  private var library: ReaderID? { reader.online ? reader.library.selectedLibrary : nil }
  private var localAvailable: Bool {
    reader.downloads.allowed
      && reader.downloads.books.values.contains { $0.valid && (library == nil || $0.book.libraryId == library) }
  }

  var body: some View {
    let local = localAvailable || scope == .local
    let input = Input(local: localOnly, text: localOnly ? localText : text)
    let term = localOnly ? localQuery : query
    VStack(spacing: 10) {
      if reader.online {
        Picker("搜索范围", selection: $scope) {
          ForEach(Scope.allCases.filter { $0 != .local || local }, id: \.self) { item in
            Text(item.rawValue).tag(item)
          }
        }.pickerStyle(.segmented).padding(.horizontal, 20)
      } else {
        Label("当前离线 · 搜索本机下载和缓存详情", systemImage: "wifi.slash")
          .font(.footnote).foregroundStyle(Color.muted).padding(.horizontal, 18)
      }
      if searching && input.text.isEmpty && reader.settings.rememberSearches {
        recent
      }
      if let link = BookLink(term) {
        shared(link)
      } else if term.contains("://") {
        StatusLine("无法识别这个链接。请粘贴完整的 Audnext 书籍分享链接。").padding(20)
      } else if !reader.online || scope == .local {
        LocalBookResults(library: library, query: localQuery)
      } else if scope == .authors || scope == .narrators {
        EntityResults(kind: scope == .authors ? .authors : .narrators, library: library, query: query)
      } else {
        CatalogResults(filter: $filter, rememberSort: true)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .readerPage("找书")
    .toolbar { if reader.online { ToolbarItem(placement: .topBarTrailing) { LibraryPicker() } } }
    .searchable(
      text: localOnly ? $localText : $text,
      isPresented: $searching,
      placement: .navigationBarDrawer(displayMode: .always),
      prompt: "搜索书名、作者或演播者"
    )
    .autocorrectionDisabled()
    .onSubmit(of: .search) { commit(input.text) }
    .onChange(of: library, initial: true) { _, library in filter.library = library }
    .onChange(of: reader.online, initial: true) {
      if !reader.online { scope = .local }
    }
    .onChange(of: reader.rules.recentItemSort, initial: true) {
      if query.isEmpty {
        filter.sort = browseSort
      } else if reader.rules.recentItemSort != true && filter.sort == .recent {
        filter.sort = .relevance
      }
    }
    .task(id: input) {
      let term = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard (input.local ? localQuery : query) != term else { return }
      if !term.isEmpty {
        do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
      }
      guard !Task.isCancelled, input.local == localOnly else { return }
      if input.local { localQuery = term } else { apply(term) }
    }
  }

  @ViewBuilder private var recent: some View {
    let history = reader.settings.recentSearches(in: library, local: localOnly)
    if !history.isEmpty {
      VStack(spacing: 0) {
        HStack {
          Text("最近搜索").font(.subheadline.bold()).foregroundStyle(Color.ink)
          Spacer()
          Button("清空") { reader.settings.removeSearch(in: library, local: localOnly) }
            .font(.subheadline).frame(minHeight: 40)
        }
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(history, id: \.self) { word in
              Button(word) { commit(word) }
                .lineLimit(1).font(.subheadline.weight(.medium)).padding(.horizontal, 15)
                .frame(minHeight: 40).background(Color.foam, in: Capsule())
                .contextMenu {
                  Button("删除记录", systemImage: "trash", role: .destructive) {
                    reader.settings.removeSearch(word, in: library, local: localOnly)
                  }
                }
            }
          }
        }.scrollIndicators(.hidden)
      }.padding(.horizontal, 20)
    }
  }

  @ViewBuilder private func shared(_ link: BookLink) -> some View {
    if link.origin == reader.site.origin {
      NavigationLink(value: ReaderRoute.shared(link)) {
        HStack {
          Label("打开分享的书籍", systemImage: "book")
          Spacer()
          if let ms = link.atMs { Text(ListeningTime.clock(ms)).font(.caption.monospacedDigit()) }
          Image(systemName: "chevron.right")
        }.readerCard()
      }.padding(20)
    } else {
      StatusLine("这本书来自 \(link.origin.value)，请先在对应的站点登录。").padding(20)
    }
  }

  private func commit(_ value: String) {
    let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if localOnly {
      localText = term
      localQuery = term
    } else {
      text = term
      apply(term)
    }
    reader.settings.remember(LibrarySearch(term, in: library, local: localOnly))
  }

  private func apply(_ term: String) {
    if term.isEmpty { filter.sort = browseSort } else if query.isEmpty { filter.sort = .relevance }
    query = term
    filter.text = term.contains("://") ? "" : term
  }

  private var browseSort: CatalogFilter.Sort {
    reader.rules.recentItemSort == true ? reader.settings.browseSort : .title
  }
}

struct LocalBookResults: View {
  @Environment(\.scenePhase) private var phase
  @State private var cached: [CachedAlbum] = []
  @State private var reading = false
  @Environment(ReaderContext.self) private var reader
  let library: ReaderID?
  let query: String

  var body: some View {
    let manager = reader.downloads
    let matches = manager.localBooks(matching: query, library: library)
    let downloaded = Set(matches.map { $0.book.id })
    let browsing =
      reader.online
      ? []
      : cached.filter {
        $0.matches(query, library: library, excluding: downloaded)
      }
    ScrollView {
      LazyVStack(spacing: 6) {
        if matches.isEmpty && reading {
          ProgressView().padding()
        } else if matches.isEmpty && browsing.isEmpty {
          ContentUnavailableView(
            "没有匹配的本机书目",
            systemImage: "arrow.down.circle",
            description: Text(reader.online ? "仅显示已下载且许可有效的专辑。" : "试试搜索书名、作者或演播者。联网打开过的详情可在 12 小时内浏览。")
          )
          NavigationLink("管理下载", value: ReaderRoute.downloads).buttonStyle(.bordered)
        }
        ForEach(matches) { copy in
          let book = copy.book
          BookRow(
            item: book.id,
            title: book.title,
            subtitle: [book.author, book.narrator].filter { !$0.isEmpty }.joined(separator: " · "),
            cover: book.cover,
            time: manager.positions[copy.id]?.position.bookMs,
            duration: book.durationMs,
            playable: reader.rules.webPlayback,
            version: copy.id,
            card: AlbumPreview(book, at: manager.positions[copy.id]?.position.bookMs),
            search: LibrarySearch(query, in: library, local: true)
          )
        }
        if !browsing.isEmpty {
          VStack(alignment: .leading, spacing: 5) {
            Label("缓存详情", systemImage: "text.book.closed")
              .font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            Text("可浏览简介和搜索章节，联网刷新后才能播放。")
              .font(.caption).foregroundStyle(Color.muted)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
          ForEach(browsing) { item in
            let preview = item.preview
            BookRow(
              item: item.id,
              title: preview.title,
              subtitle: [preview.authors, preview.narrators, ListeningTime.duration(preview.durationMs)]
                .filter { !$0.isEmpty }.joined(separator: " · "),
              cover: preview.cover,
              card: preview,
              search: LibrarySearch(query, in: library, local: true)
            )
          }
        }
      }.padding(.horizontal, 18).padding(.bottom, 20)
    }.scrollDismissesKeyboard(.interactively)
      .task(id: reader.online || phase != .active ? nil : reader.library.cacheRevision) {
        guard !reader.online, phase == .active else { cached = []; reading = false; return }
        reading = true
        let entries = await reader.library.cache.albums()
        guard !Task.isCancelled else { return }
        cached = entries
        reading = false
        while let expiry = cached.map(\.expiresAt).min(), !Task.isCancelled {
          try? await Task.sleep(for: .seconds(min(AlbumSnapshot.lifetime, max(0, expiry.timeIntervalSinceNow))))
          guard !Task.isCancelled else { return }
          cached.removeAll { $0.expiresAt <= .now }
        }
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
        NavigationLink(value: ReaderRoute.catalog(entity.name, filter, search: LibrarySearch(query, in: library))) {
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
