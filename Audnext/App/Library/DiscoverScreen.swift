import SwiftUI

struct DiscoverScreen: View {
  private struct Scope: Hashable {
    let library: ReaderID?
    let online: Bool
    let local: [ReaderID]
  }
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  @State private var deck: RecommendationDeck?
  @State private var filter: CatalogFilter?
  @State private var active: Scope?
  @State private var loading = false
  @State private var problem: String?
  @State private var request = ReaderID()
  @State private var moreRequest = ReaderID()

  private var scope: Scope {
    Scope(
      library: reader.library.selectedLibrary,
      online: reader.online,
      local: reader.online || !reader.downloads.allowed ? [] : reader.downloads.ordered.filter(\.valid).map(\.id)
    )
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text("发现").font(.largeTitle.bold()).foregroundStyle(Color.ink)
          Spacer()
          if reader.online {
            LibraryPicker(); SearchLink()
          } else {
            NavigationLink("本机下载", value: ReaderRoute.downloads)
            SearchLink()
          }
        }
        if let problem { StatusLine(problem) { Task { await load(refresh: true) } } }
        if let deck, let featured = deck.featured {
          let offline = filter == nil
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              SectionTitle(offline ? "换个故事" : "随心听")
              if deck.cards.count > 1 {
                Button("换一本", systemImage: "shuffle") { change(backward: false) }
                  .font(.subheadline.weight(.medium)).frame(minHeight: 40)
              }
            }
            FeaturedRecommendation(book: featured, offline: offline)
              .id(featured.id).transition(.opacity)
              .simultaneousGesture(
                DragGesture(minimumDistance: 30).onEnded { value in
                  if abs(value.translation.width) > max(42, abs(value.translation.height) * 1.4) {
                    change(backward: value.translation.width > 0)
                  }
                }
              )
              .accessibilityAction(named: "换一本") { change(backward: false) }
          }
          if !deck.rail.isEmpty {
            if offline {
              OfflineRail(books: deck.rail)
            } else {
              BookRail(
                title: filter?.listening == .notStarted ? "还没听过" : "更多故事",
                books: deck.rail,
                route: filter.map { ReaderRoute.catalog("更多故事", $0) }
              )
            }
          }
        } else if loading {
          ProgressView().frame(maxWidth: .infinity, minHeight: 240)
        } else {
          ContentUnavailableView(reader.online ? "书库还没有可收听的书" : "还没有可收听的离线书籍", systemImage: "headphones")
        }
        if reader.online {
          NavigationLink(value: ReaderRoute.search) {
            HStack(spacing: 12) {
              Image(systemName: "magnifyingglass")
              VStack(alignment: .leading, spacing: 5) {
                Text("找书").font(.headline)
                Text("按书名、作者或演播者浏览").font(.caption).foregroundStyle(Color.muted)
              }
              Spacer()
              Image(systemName: "chevron.right")
            }.readerCard()
          }
        }
      }.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 30)
    }
    .toolbar(.hidden, for: .navigationBar)
    .background { ReaderBackdrop() }
    .task(id: scope) { await load() }
    .task(id: deck?.featured?.id) { await loadMore() }
    .refreshable { await load(refresh: true) }
  }

  private func change(backward: Bool) {
    withAnimation(motion ? .easeInOut(duration: 0.2) : nil) { deck?.step(backward: backward) }
  }

  private func load(refresh: Bool = false) async {
    let target = scope
    if target == active && !refresh && deck != nil { return }
    let token = ReaderID()
    request = token
    moreRequest = ReaderID()
    if target != active { deck = nil }
    loading = true
    problem = nil
    defer { if request == token { loading = false } }
    var updated = RecommendationDeck(scope: reader.api.identity.accountKey, library: target.library)
    var requested: CatalogFilter?
    if target.online {
      var query = CatalogFilter(library: target.library, listening: .notStarted)
      do {
        let picks = try? await reader.api.books(query, limit: 30)
        if let picks, !picks.items.isEmpty {
          updated.append(picks)
        } else {
          try Task.checkCancellation()
          query.listening = .all
          updated.append(try await reader.api.books(query, limit: 30))
        }
        requested = query
      } catch {
        guard request == token, !Task.isCancelled else { return }
        problem = ReaderError.message(error)
      }
    }
    guard request == token, target == scope, !Task.isCancelled else { return }
    if requested == nil && reader.downloads.allowed {
      let local = reader.downloads.ordered.filter {
        $0.valid && (target.library == nil || target.library == $0.book.libraryId || !target.online)
      }
      updated.append(Page(items: local.map(\.summary), nextCursor: nil))
    }
    filter = requested
    active = target
    deck = updated
  }

  private func loadMore() async {
    guard let filter, let deck, deck.needsPage, let cursor = deck.cursor, active == scope else { return }
    let token = ReaderID()
    moreRequest = token
    do {
      let page = try await reader.api.books(filter, cursor: cursor, limit: 30)
      guard moreRequest == token, !Task.isCancelled, self.deck?.cursor == cursor, active == scope else { return }
      self.deck?.append(page)
    } catch {
      if moreRequest == token, !Task.isCancelled { problem = ReaderError.message(error) }
    }
  }
}

private struct FeaturedRecommendation: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  let book: BookSummary
  let offline: Bool
  @State private var tint = Color.forest

  var body: some View {
    let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 18))
    layout {
      BookArtwork(cover: book.cover, title: book.title, size: 360, radius: 16)
        .frame(width: 125, height: 158).shadow(color: .black.opacity(0.16), radius: 9, y: 6)
      VStack(alignment: .leading, spacing: 10) {
        NavigationLink(
          value: ReaderRoute.book(book.id, version: offline ? book.mediaVersionId : nil, preview: AlbumPreview(book))
        ) {
          Text(book.title).font(.title3.bold()).lineLimit(3).multilineTextAlignment(.leading)
        }.foregroundStyle(Color.ink)
        Text(book.author).font(.subheadline).foregroundStyle(Color.muted).lineLimit(2)
        if book.durationMs != nil, book.author != ListeningTime.duration(book.durationMs) {
          Text(ListeningTime.duration(book.durationMs)).font(.caption).foregroundStyle(Color.muted)
        }
        Button("听一听", systemImage: "play.fill") {
          reader.play(
            PlayRequest(book.id, title: book.title, download: offline ? book.mediaVersionId : nil),
            preview: AlbumPreview(book)
          )
        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(!reader.rules.webPlayback)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(18)
    .background(
      LinearGradient(
        colors: [tint.opacity(0.28), tint.opacity(0.055)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      ),
      in: RoundedRectangle(cornerRadius: 24)
    )
    .readerSurface(radius: 24)
    .task(id: book.cover) {
      tint = Color.forest
      if let color = await reader.covers.tint(book.cover), !Task.isCancelled { tint = color }
    }
  }
}

private struct OfflineRail: View {
  @Environment(ReaderContext.self) private var reader
  let books: [BookSummary]
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitle("更多离线书籍", route: .downloads)
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: 15) {
          ForEach(books) { book in
            Button {
              reader.play(
                PlayRequest(book.id, title: book.title, download: book.mediaVersionId),
                preview: AlbumPreview(book)
              )
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                BookArtwork(cover: book.cover, title: book.title).frame(width: 108, height: 130)
                Text(book.title).font(.subheadline.bold()).lineLimit(2)
              }.frame(width: 108)
            }.buttonStyle(.plain)
          }
        }
      }.scrollIndicators(.hidden)
    }
  }
}
