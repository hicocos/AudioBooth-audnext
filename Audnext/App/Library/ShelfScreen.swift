import SwiftUI

struct ShelfScreen: View {
  enum ShelfTab: String, CaseIterable {
    case books = "收藏"
    case tracks = "单集"
    case lists = "书单"
    case recent = "在听"
  }
  @Environment(ReaderContext.self) private var reader
  private var tab: ShelfTab { reader.shelfTab }

  var body: some View {
    @Bindable var reader = reader
    VStack(spacing: 12) {
      HStack {
        Text("书架").font(.largeTitle.bold()).foregroundStyle(Color.ink)
        Spacer()
        NavigationLink(value: ReaderRoute.downloads) {
          Image(systemName: "arrow.down.circle").font(.title3).frame(width: 44, height: 44)
        }.accessibilityLabel("本机下载")
        SearchLink()
      }.padding(.horizontal, 20).padding(.top, 12)
      Picker("书架内容", selection: $reader.shelfTab) {
        ForEach(ShelfTab.allCases, id: \.self) { item in
          if item != .tracks || reader.rules.trackFavorites == true {
            Text(item.rawValue).tag(item)
          }
        }
      }.pickerStyle(.segmented).padding(.horizontal, 20)
      switch tab {
      case .books: FavoriteBooks()
      case .tracks: FavoriteTracksList()
      case .lists: CollectionsList()
      case .recent:
        ScrollView {
          LazyVStack(spacing: 5) {
            HStack {
              LibraryPicker(); Spacer()
            }
            ForEach(reader.library.listening.items) { book in ContinuingRow(book: book) }
            PageFooter(store: reader.library.listening, empty: "还没有在听的书") { more in
              await reader.library.loadRecent(more: more)
            }
          }.padding(.horizontal, 20)
        }
        .task(id: reader.library.selectedLibrary) { await reader.library.reloadHome() }
        .refreshable { await reader.library.loadRecent() }
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .background { ReaderBackdrop() }
    .onChange(of: reader.rules.trackFavorites) {
      if reader.rules.trackFavorites != true && tab == .tracks { reader.shelfTab = .books }
    }
  }
}

private struct FavoriteBooks: View {
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<BookSummary>()
  @State private var grid = true

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 12) {
        HStack {
          Label("最近收藏", systemImage: "clock").font(.subheadline.weight(.medium))
          Spacer()
          SymbolButton(grid ? "列表视图" : "封面视图", grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
        }.foregroundStyle(Color.muted)
        BookResults(books: store.items, grid: grid)
        PageFooter(store: store, empty: "书架还是空的") { more in await load(more) }
        if store.loaded && store.items.isEmpty {
          Button("去发现看看") { reader.tab = .discover }
        }
      }.padding(.horizontal, 20).padding(.bottom, 22)
    }
    .task(id: reader.library.changes) { await load(false) }
    .refreshable { await load(false) }
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { try await reader.api.shelf(cursor: $0) }
  }
}

private struct FavoriteTracksList: View {
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<FavoriteTrack>()
  @State private var pick: FavoriteTrack?

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 6) {
        if let first = playable.first, reader.rules.webPlayback {
          Button {
            reader.play(first, then: Array(playable.dropFirst()))
          } label: {
            Label(store.nextCursor == nil ? "播放全部" : "播放已加载的单集", systemImage: "play.fill")
              .font(.subheadline.bold())
              .frame(maxWidth: .infinity, minHeight: 46)
              .background(Color.foam, in: RoundedRectangle(cornerRadius: 14))
          }
          .padding(.vertical, 8)
        }
        ForEach(store.items) { favorite in
          HStack(spacing: 10) {
            Button {
              if let selected = request(favorite) { reader.play(selected) }
            } label: {
              HStack(spacing: 12) {
                BookArtwork(cover: favorite.item.cover, title: favorite.item.title, radius: 9)
                  .frame(width: 54, height: 61)
                VStack(alignment: .leading, spacing: 5) {
                  Text(favorite.track.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                  Text(favorite.item.title).font(.caption).foregroundStyle(Color.muted)
                  Text(favorite.selection == nil ? "版本已变化或暂不可播" : ListeningTime.duration(favorite.track.durationMs))
                    .font(.caption2).foregroundStyle(Color.muted)
                }
                .multilineTextAlignment(.leading).lineLimit(1)
                Spacer(minLength: 0)
              }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(favorite.selection == nil || !reader.rules.webPlayback)
            Menu {
              NavigationLink(value: ReaderRoute.book(favorite.item.id)) { Label("专辑详情", systemImage: "book") }
              if let entry = request(favorite), reader.rules.webPlayback {
                Button("加入待播", systemImage: "text.badge.plus") { reader.enqueue(entry) }
              }
              if reader.rules.collectionTracks == true, favorite.selection != nil {
                Button("加入书单", systemImage: "text.badge.plus") { pick = favorite }
              }
              Button("取消单集收藏", systemImage: "heart.slash", role: .destructive) {
                Task {
                  do {
                    try await reader.library.setTrackFavorite(false, item: favorite.item.id, track: favorite.id)
                  } catch { reader.message = ReaderError.message(error) }
                }
              }
            } label: {
              Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("单集操作")
          }
          .padding(.vertical, 7)
        }
        PageFooter(store: store, empty: "还没有收藏单集") { more in await load(more) }
      }.padding(.horizontal, 20)
    }
    .task(id: reader.library.tracksChanged) { await load(false) }
    .refreshable { await load(false) }
    .sheet(item: $pick) { favorite in
      AddToCollection(members: [CollectionMember(favorite.item.id, track: favorite.track.id)])
    }
  }

  private var playable: [PlayRequest] { store.items.compactMap(request) }

  private func request(_ item: FavoriteTrack) -> PlayRequest? {
    guard let selection = item.selection else { return nil }
    return PlayRequest(item.item.id, title: item.item.title, selection: selection)
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { try await reader.api.trackFavorites(cursor: $0) }
  }
}
