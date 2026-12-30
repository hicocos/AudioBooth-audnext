import Combine
import SwiftUI

enum ReaderRoute: Hashable {
  case book(
    ReaderID,
    version: ReaderID? = nil,
    search: LibrarySearch? = nil,
    preview: AlbumPreview? = nil,
    source: ReaderID? = nil
  )
  case shared(BookLink)
  case catalog(String, CatalogFilter, search: LibrarySearch? = nil)
  case search
  case continuing
  case albumFavorites(ReaderID, String)
  case collection(ReaderID)
  case lists
  case conflicts
  case listening
  case localHistory
  case history
  case completedHistory
  case marks
  case preferences
  case playbackPreferences
  case accounts
  case devices
  case security
  case membership
  case exportRecords
  case diagnostics(ReaderID?)
  case email
  case notifications
  case feedback
  case downloads
  case about
}

struct ReaderTabs: View {
  @Environment(ReaderContext.self) private var reader

  @State private var centralIcon: UIImage?
  private struct CoverKey: Equatable {
    let cover: Cover?
    let playing: Bool
    let online: Bool
  }

  var body: some View {
    let icon = CoverKey(
      cover: reader.player.displayedCover,
      playing: reader.player.wantsPlayback,
      online: reader.online
    )
    TabView(
      selection: Binding(
        get: { reader.tab },
        set: { tab in
          if tab == .player {
            reader.openPlayer(resumePaused: reader.tab != .player && reader.settings.resumeOnOpen)
          } else {
            reader.tab = tab
          }
        }
      )
    ) {
      if !reader.offlineOnly {
        ReaderStack { HomeScreen() }
          .tabItem { Label("首页", systemImage: "house") }.tag(ReaderTab.home)
      }
      ReaderStack { DiscoverScreen() }
        .tabItem { Label("发现", systemImage: "safari") }.tag(ReaderTab.discover)
      ReaderStack(mini: false) { PlayerScreen() }
        .tabItem {
          if let centralIcon {
            Image(uiImage: centralIcon).renderingMode(.original)
          } else {
            Image(systemName: "play.circle.fill")
          }
          Text("播放")
        }.tag(ReaderTab.player)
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
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
      reader.covers.releaseMemory()
    }
    .task(id: icon) {
      guard let cover = icon.cover else { centralIcon = nil; return }
      let image = try? await reader.covers.image(cover, size: 120)
      guard !Task.isCancelled else { return }
      centralIcon = image.map { Self.tabArtwork($0, playing: icon.playing) }
    }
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

  private static func tabArtwork(_ cover: UIImage, playing: Bool) -> UIImage {
    let bounds = CGRect(x: 0, y: 0, width: 29, height: 29)
    let renderer = UIGraphicsImageRenderer(bounds: bounds)
    return renderer.image { context in
      UIBezierPath(ovalIn: bounds).addClip()
      let scale = 29 / max(1, min(cover.size.width, cover.size.height))
      let w = cover.size.width * scale
      let h = cover.size.height * scale
      cover.draw(in: CGRect(x: (29 - w) / 2, y: (29 - h) / 2, width: w, height: h))
      // UIGraphicsRendererContext.fill uses copy blending. A translucent
      // overlay should darken the cover without erasing it.
      context.cgContext.setFillColor(UIColor.black.withAlphaComponent(0.24).cgColor)
      context.cgContext.setBlendMode(.normal)
      context.cgContext.fill(bounds)
      let symbol = playing ? "waveform" : "play.fill"
      let config = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
      if let icon = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(
        .white,
        renderingMode: .alwaysOriginal
      ) {
        icon.draw(at: CGPoint(x: (29 - icon.size.width) / 2 + (playing ? 0 : 1), y: (29 - icon.size.height) / 2))
      }
    }.withRenderingMode(.alwaysOriginal)
  }

  private func clear(_ text: String) {
    if reader.message == text { reader.message = nil }
    if reader.player.notice == text { reader.player.notice = nil }
  }
}

private struct ReaderStack<Content: View>: View {
  @Environment(ReaderContext.self) private var reader
  @State private var path: [ReaderRoute] = []
  @Namespace private var covers
  @Environment(\.readerMotion) private var motion
  @Environment(\.verticalSizeClass) private var vertical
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
    .environment(\.coverSpace, motion && vertical != .compact ? covers : nil)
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
    case .book(let id, let version, let search, let preview, let source):
      BookScreen(id: id, version: version, preview: preview)
        .id(id).modifier(CoverDestination(id: source, space: covers))
        .onAppear { reader.settings.remember(search) }
    case .shared(let link):
      if link.origin == reader.site.origin { BookScreen(id: link.item, shared: link) }
    case .catalog(let title, let filter, let search):
      CatalogScreen(title: title, initial: filter).onAppear { reader.settings.remember(search) }
    case .search: SearchScreen()
    case .continuing:
      if reader.online { ContinuingScreen() } else { ReadingHistoryScreen() }
    case .lists: CollectionsList().readerPage("书单")
    case .albumFavorites(let id, let title): FavoriteTracksList(album: id).readerPage(title)
    case .collection(let id): CollectionScreen(id: id)
    case .conflicts: SyncScreen()
    case .listening: ListeningScreen()
    case .localHistory: ListeningJournalScreen()
    case .history: ReadingHistoryScreen()
    case .completedHistory: ReadingHistoryScreen(completed: true)
    case .marks: BookmarkIndexScreen()
    case .preferences: PreferencesScreen()
    case .playbackPreferences: PreferencesScreen(start: .player)
    case .accounts: AccountsScreen()
    case .devices: DevicesScreen()
    case .security: AccountSecurityScreen()
    case .membership: MembershipScreen()
    case .exportRecords: RecordExportScreen()
    case .diagnostics(let item): ConnectionCheckScreen(item: item)
    case .email: EmailScreen()
    case .notifications: InboxScreen()
    case .feedback: FeedbackScreen()
    case .downloads: DownloadsScreen()
    case .about: AboutScreen()
    }
  }
}
