import SwiftUI

enum ReaderRoute: Hashable {
  case book(ReaderID)
  case shared(BookLink)
  case catalog(String, CatalogFilter)
  case search
  case continuing
  case albumFavorites(ReaderID, String)
  case collection(ReaderID)
  case lists
  case conflicts
  case listening
  case localHistory
  case marks
  case preferences
  case accounts
  case devices
  case email
  case notifications
  case feedback
  case downloads
  case about
}

struct ReaderTabs: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    @Bindable var reader = reader
    TabView(selection: $reader.tab) {
      if !reader.offlineOnly {
        ReaderStack { HomeScreen() }
          .tabItem { Label("首页", systemImage: "house") }.tag(ReaderTab.home)
      }
      ReaderStack { DiscoverScreen() }
        .tabItem { Label("发现", systemImage: "safari") }.tag(ReaderTab.discover)
      ReaderStack(mini: false) { PlayerScreen() }
        .tabItem { Label("播放", systemImage: "play.circle.fill") }.tag(ReaderTab.player)
      if reader.offlineOnly {
        ReaderStack { DownloadsScreen() }
          .tabItem { Label("下载", systemImage: "arrow.down.circle") }.tag(ReaderTab.shelf)
      } else {
        ReaderStack { ShelfScreen() }.id(reader.shelfSequence)
          .tabItem { Label("书架", systemImage: "books.vertical") }.tag(ReaderTab.shelf)
      }
      ReaderStack { ProfileScreen() }
        .tabItem { Label("我的", systemImage: "person") }.tag(ReaderTab.profile).badge(reader.unread)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if reader.requiresConsent {
        Button {
          Task { await reader.resumeNetwork() }
        } label: {
          Label("局域网连接已暂停，点此重新确认", systemImage: "lock.open")
            .font(.footnote.bold()).foregroundStyle(Color.rust)
            .frame(maxWidth: .infinity, minHeight: 40).background(.regularMaterial)
        }
      }
    }
    .onChange(of: reader.player.speed) { _, rate in reader.settings.speed = rate }
    .overlay(alignment: .top) {
      if let text = reader.message ?? reader.player.notice {
        Button {
          clear(text)
        } label: {
          HStack(alignment: .firstTextBaseline) {
            Text(text).multilineTextAlignment(.leading)
            Image(systemName: "xmark").font(.caption)
          }
          .font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
          .padding(.vertical, 13).padding(.horizontal, 18)
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
          .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
        }
        .padding(12)
        .task(id: text) {
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
          clear(text)
        }
      }
    }
  }

  private func clear(_ text: String) {
    if reader.message == text { reader.message = nil }
    if reader.player.notice == text { reader.player.notice = nil }
  }
}

private struct ReaderStack<Content: View>: View {
  @Environment(ReaderContext.self) private var reader
  @State private var path: [ReaderRoute] = []
  let mini: Bool
  let content: Content

  init(mini: Bool = true, @ViewBuilder content: () -> Content) {
    self.mini = mini
    self.content = content()
  }

  var body: some View {
    NavigationStack(path: $path) {
      content.navigationDestination(for: ReaderRoute.self, destination: destination)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if mini, reader.player.current != nil { MiniPlayer() }
    }
    .onChange(of: reader.playSequence) {
      if !mini { path.removeAll() }
    }
  }

  @ViewBuilder
  private func destination(_ route: ReaderRoute) -> some View {
    switch route {
    case .book(let id): BookScreen(id: id)
    case .shared(let link):
      if link.origin == reader.site.origin { BookScreen(id: link.item, shared: link) }
    case .catalog(let title, let filter): CatalogScreen(title: title, initial: filter)
    case .search: SearchScreen()
    case .continuing: ContinuingScreen()
    case .lists: CollectionsList().readerPage("书单")
    case .albumFavorites(let id, let title): FavoriteTracksList(album: id).readerPage(title)
    case .collection(let id): CollectionScreen(id: id)
    case .conflicts: SyncScreen()
    case .listening: ListeningScreen()
    case .localHistory: ListeningJournalScreen()
    case .marks: BookmarkIndexScreen()
    case .preferences: PreferencesScreen()
    case .accounts: AccountsScreen()
    case .devices: DevicesScreen()
    case .email: EmailScreen()
    case .notifications: InboxScreen()
    case .feedback: FeedbackScreen()
    case .downloads: DownloadsScreen()
    case .about: AboutScreen()
    }
  }
}
