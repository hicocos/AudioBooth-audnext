import SwiftUI

struct ShelfScreen: View {
  enum ShelfTab: String, CaseIterable {
    case books = "收藏"
    case lists = "书单"
    case recent = "在听"

    var offlineTitle: String {
      switch self {
      case .books: "本机书目"
      case .lists: "离线书单"
      case .recent: "本机记录"
      }
    }
  }
  @Environment(ReaderContext.self) private var reader
  private var tab: ShelfTab { reader.shelfTab }
  @Environment(\.readerMotion) private var motion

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
          Text(reader.online ? item.rawValue : item.offlineTitle).tag(item)
        }
      }.pickerStyle(.segmented).padding(.horizontal, 20)
      if !reader.online {
        HStack {
          Label("当前离线", systemImage: "wifi.slash")
          Spacer()
          Button("重新连接") { Task { await reader.resumeNetwork() } }
            .disabled(reader.refreshing)
        }.font(.subheadline).padding(.horizontal, 20).frame(minHeight: 36)
        switch tab {
        case .books: LocalBookResults(library: nil, query: "")
        case .lists: CollectionsList()
        case .recent: DeviceHistory(term: "")
        }
      } else {
        onlineShelf
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .background { ReaderBackdrop() }
    .simultaneousGesture(
      DragGesture(minimumDistance: 38).onEnded { value in
        guard abs(value.translation.width) > max(75, abs(value.translation.height) * 2.4),
          let index = ShelfTab.allCases.firstIndex(of: tab)
        else { return }
        let next = index + (value.translation.width > 0 ? -1 : 1)
        if ShelfTab.allCases.indices.contains(next) {
          withAnimation(motion ? .easeInOut(duration: 0.2) : nil) { reader.shelfTab = ShelfTab.allCases[next] }
        }
      }
    )
  }

  @ViewBuilder private var onlineShelf: some View {
    switch tab {
    case .books: FavoriteShelf()
    case .lists: CollectionsList()
    case .recent:
      ScrollView {
        LazyVStack(spacing: 5) {
          HStack {
            LibraryPicker()
            Spacer()
            NavigationLink(value: ReaderRoute.completedHistory) {
              Label("已听完", systemImage: "checkmark.circle").font(.subheadline.weight(.medium))
                .frame(minHeight: 44).contentShape(Rectangle())
            }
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
}

private struct FavoriteShelf: View {
  private enum Mode: String, CaseIterable {
    case albums = "收藏专辑"
    case groups = "按专辑看单集"
    case tracks = "全部单集"
  }
  @Environment(ReaderContext.self) private var reader
  @State private var mode: Mode = .albums

  var body: some View {
    if reader.rules.trackFavorites == true {
      HStack(spacing: 5) {
        ForEach(Mode.allCases, id: \.self) { choice in
          Button(choice.rawValue) { mode = choice }
            .font(.subheadline.weight(mode == choice ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.77)
            .foregroundStyle(mode == choice ? Color.forest : Color.muted)
            .padding(.horizontal, 10).frame(minHeight: 36)
            .background(mode == choice ? Color.foam : .clear, in: Capsule())
            .accessibilityAddTraits(mode == choice ? .isSelected : [])
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 16)
      switch mode {
      case .albums: FavoriteBooks()
      case .groups: FavoriteAlbumList()
      case .tracks: FavoriteTracksList()
      }
    } else {
      FavoriteBooks()
    }
  }
}

private struct FavoriteAlbumList: View {
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<FavoriteAlbum>()

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 15) {
        ForEach(store.items) { album in
          NavigationLink(value: ReaderRoute.albumFavorites(album.id, album.item.title)) {
            HStack(spacing: 14) {
              BookArtwork(cover: album.item.cover, title: album.item.title).frame(width: 62, height: 70)
              VStack(alignment: .leading, spacing: 7) {
                Text(album.item.title).font(.headline).lineLimit(2).foregroundStyle(Color.ink)
                Text("\(album.trackCount) 集收藏").font(.caption).foregroundStyle(Color.muted)
              }
              Spacer()
              Image(systemName: "chevron.right").font(.caption)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
        PageFooter(store: store, empty: "还没有收藏单集") { more in await load(more) }
      }.padding(.horizontal, 20)
    }
    .task(id: reader.library.tracksChanged) { await load(false) }
    .refreshable { await load(false) }
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { try await reader.api.favoriteAlbums(cursor: $0) }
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

struct FavoriteTracksList: View {
  var album: ReaderID?
  @State private var preparing = false
  @State private var command: Task<Void, Never>?
  @State private var choosing = ReaderID()
  @State private var problem: String?
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<FavoriteTrack>()
  @State private var pick: FavoriteTrack?

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 6) {
        if let problem { StatusLine(problem) }
        if !store.items.isEmpty && reader.rules.webPlayback {
          Button {
            if preparing { cancelSelection() } else { start() }
          } label: {
            Label(
              preparing ? "正在整理单集，点此取消" : album == nil ? "全部单集连播" : "本专辑收藏连播",
              systemImage: preparing ? "xmark" : "play.fill"
            )
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.foam, in: RoundedRectangle(cornerRadius: 14))
          }
          .padding(.vertical, 8)
        }
        ForEach(store.items) { favorite in
          HStack(spacing: 10) {
            Button {
              if let selected = favorite.request { start(from: selected.id) }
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
              if let chosen = favorite.request, reader.rules.webPlayback {
                Button("从这集开始连播", systemImage: "play.circle") { start(from: chosen.id) }
                Button("只播放这一集", systemImage: "play") {
                  cancelSelection()
                  reader.play(chosen, then: [], preview: AlbumPreview(favorite.item))
                }
              }
              NavigationLink(value: ReaderRoute.book(favorite.item.id, preview: AlbumPreview(favorite.item))) {
                Label("专辑详情", systemImage: "book")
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
    .onDisappear { cancelSelection() }
    .sheet(item: $pick) { favorite in
      AddToCollection(members: [CollectionMember(favorite.item.id, track: favorite.track.id)])
    }
  }

  private func cancelSelection() {
    command?.cancel()
    choosing = ReaderID()
    command = nil
    preparing = false
  }

  private func start(from selection: CollectionMember? = nil) {
    cancelSelection()
    let token = choosing
    let revision = reader.library.tracksChanged
    let sequence = reader.playSequence
    let prefix = Page(items: store.items, nextCursor: store.nextCursor)
    let visited = store.visited
    preparing = true
    problem = nil
    command = Task {
      defer { if choosing == token { preparing = false; command = nil } }
      do {
        let start = try await reader.api.favoriteStart(
          album: album,
          visible: prefix,
          visited: visited,
          selected: selection
        )
        guard reader.active, !Task.isCancelled, choosing == token, sequence == reader.playSequence else { return }
        guard reader.library.tracksChanged == revision else {
          problem = "收藏已变化，请重新开始连播。"
          return
        }
        reader.play(
          start.current,
          then: start.following,
          precededBy: start.earlier,
          preview: start.source.preview(for: start.current),
          favorites: start.source
        )
      } catch {
        if !Task.isCancelled && choosing == token { problem = ReaderError.message(error) }
      }
    }
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { try await reader.api.trackFavorites(item: album, cursor: $0) }
  }
}
