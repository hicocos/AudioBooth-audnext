import Foundation
import Network
import Observation
import UIKit

enum ReaderTab: Hashable { case home, discover, player, shelf, profile }

@MainActor @Observable
final class ReaderContext {
  let api: ReaderAPI
  let site: Site
  let library: ReaderLibrary
  let player: ReaderPlayer
  let covers: CoverStore
  let progress: ProgressQueue
  let sessions: PlaybackSessions
  let settings: ReaderSettings
  let downloads: Downloads
  let bookmarks: BookmarkOutbox
  var tab: ReaderTab = .home
  var playSequence = 0
  var message: String?
  var unread = 0
  var feedbackRevision = 0
  var online = true
  var offlineOnly: Bool
  var refreshing = false
  var active = true
  @ObservationIgnored private let monitor = NWPathMonitor()
  @ObservationIgnored private var grace: UIBackgroundTaskIdentifier = .invalid
  @ObservationIgnored private var graceId = ReaderID()

  init(api: ReaderAPI, site: Site, rules: SiteRules, offlineOnly: Bool = false) throws {
    self.offlineOnly = offlineOnly
    self.api = api
    self.site = site
    library = ReaderLibrary(api: api, rules: rules)
    let files = try DeviceFiles(identity: api.identity)
    settings = ReaderSettings(scope: api.identity.accountKey)
    progress = try ProgressQueue(api: api, files: files)
    sessions = try PlaybackSessions(api: api, files: files)
    downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
    bookmarks = try BookmarkOutbox(api: api, files: files, downloads: downloads)
    covers = CoverStore(api: api, downloads: downloads)
    player = ReaderPlayer(
      api: api,
      sessions: sessions,
      progress: progress,
      output: AudioPlayer(covers: covers),
      downloads: downloads
    )
    downloads.networkPolicy(wifiOnly: settings.wifiOnly)
    downloads.connectivity(!offlineOnly, permitsDownloads: rules.webPlayback && rules.webDownload != false)
    if offlineOnly {
      online = false
      progress.connected = false
      tab = .shelf
    } else {
      try files.save(rules, as: "site.json")
    }
    player.restoreQueue(from: files)
    player.privateLockScreen = settings.privateLockScreen
    player.preferDownloaded = settings.preferDownloaded
    player.switchOnDisconnect = settings.switchOnDisconnect
    player.networkAvailable = !offlineOnly
    player.speed = settings.speed
    player.preference = settings.preference
    player.seekStep = settings.step
    player.saveBookmark = { [weak self] book, point in
      guard let self, active else { return }
      let note = book.timeline?.chapter(at: point.bookMs)?.title ?? book.title
      Task { [weak self] in
        guard let self, active else { return }
        do {
          let saved = try await bookmarks.create(book: book, point: point, note: note)
          message = saved ? "已添加书签。" : "书签已保存在本机。"
        } catch { message = ReaderError.message(error) }
      }
    }
  }

  var rules: SiteRules { library.rules }

  func start() async {
    monitor.pathUpdateHandler = { [weak self] path in
      let connected = path.status == .satisfied
      let wifi = connected && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
      Task { @MainActor [weak self] in
        guard let self, active else { return }
        downloads.networkPolicy(wifiOnly: settings.wifiOnly, available: wifi)
        guard online != connected else { return }
        if offlineOnly {
          if connected { await refresh() }
          return
        }
        online = connected
        progress.connected = connected
        player.networkAvailable = connected
        await api.setConnectivity(connected)
        guard active, online == connected else { return }
        if connected { player.reconnect() }
        downloads.connectivity(connected, permitsDownloads: rules.webPlayback && rules.webDownload != false)
        if connected { await refresh() }
      }
    }
    monitor.start(queue: DispatchQueue(label: "com.audnext.reader.connection"))
    if !offlineOnly { await refresh(includeSite: false) }
  }

  func refreshUnread() async {
    if let count = try? await api.unreadCount(messages: rules.siteMessages == true) { unread = count }
  }

  func refresh(includeSite: Bool = true) async {
    guard active, !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    if offlineOnly {
      do {
        let latest = try await site.rules()
        try await api.reconnect()
        guard active else { return }
        library.rules = latest
        try downloads.files.save(latest, as: "site.json")
        progress.connected = true
        online = true
        offlineOnly = false
        player.networkAvailable = true
        player.reconnect()
      } catch {
        message = ReaderError.message(error)
        return
      }
    } else if includeSite, let latest = try? await site.rules() {
      library.rules = latest
      try? downloads.files.save(latest, as: "site.json")
    }
    guard active else { return }
    if !rules.webPlayback, player.current != nil {
      player.stop()
      message = ReaderError.server(403, "APP_PLAYBACK_REQUIRED").errorDescription
    }
    async let account = api.account()
    async let inbox: Void = refreshUnread()
    async let libraries: Void = library.reloadLibraries()
    async let cleanup: Void? = try? sessions.recover()
    do {
      let value = try await account
      library.account = value
      progress.limit = min(100, max(1, value.limits.syncBatch))
    } catch { if !Task.isCancelled { message = ReaderError.message(error) } }
    if active {
      downloads.connectivity(online, permitsDownloads: rules.webPlayback && rules.webDownload != false)
      if let offline = player.offline, online {
        do { try await downloads.renew(offline.version, reserve: false) } catch {
          if downloads.books[offline.version]?.valid != true || !downloads.allowed {
            if player.offline?.version == offline.version { player.fail(error) }
          }
        }
      }
      await downloads.recoverTransfer()
      progress.retryAll()
      bookmarks.retry()
    }
    await libraries
    await inbox
    _ = await cleanup
    if includeSite { await library.reloadHome() }
  }

  func play(_ entry: PlayRequest, then queue: [PlayRequest] = []) {
    guard active else { return }
    guard rules.webPlayback else {
      message = ReaderError.server(403, "APP_PLAYBACK_REQUIRED").errorDescription
      return
    }
    if let point = entry.position, entry.id == player.current?.id, player.hasSession,
      player.timeline?.contains(point) == true
    {
      player.seek(point.bookMs)
      if !player.wantsPlayback { player.resume() }
    } else {
      player.play(entry, then: queue)
    }
    playSequence += 1
    tab = .player
  }

  func checkpoint() {
    guard active else { return }
    player.checkpoint()
    let transfer = downloads.enterBackground()
    let lease = player.syncLease
    let closing = player.current == nil ? player.operation : nil
    guard transfer != nil || lease != nil || closing != nil else { return }
    endGrace()
    let id = ReaderID()
    graceId = id
    grace = UIApplication.shared.beginBackgroundTask(withName: "Audnext save and release") { [weak self] in
      Task { @MainActor [weak self] in
        if self?.graceId == id { self?.endGrace() }
      }
    }
    Task { [weak self] in
      guard let self else { return }
      if let lease { await progress.flush(lease.branchId) }
      await transfer?.value
      await closing?.value
      if graceId == id { endGrace() }
    }
  }

  private func endGrace() {
    guard grace != .invalid else { return }
    UIApplication.shared.endBackgroundTask(grace)
    grace = .invalid
  }

  func close() async {
    active = false
    monitor.cancel()
    bookmarks.stop()
    async let transfer: Void = downloads.shutdown()
    await player.shutDown()
    await transfer
    await sessions.shutdown()
    endGrace()
    covers.clear()
  }
}

extension ReaderContext {
  func enqueue(_ item: PlayRequest) {
    guard active else { return }
    if player.current == nil {
      play(item)
      return
    }
    guard item.id != player.current?.id && !player.queue.contains(where: { $0.id == item.id }) else {
      message = "已在播放队列中。"
      return
    }
    player.queue.append(item)
    message = "已加入待播。"
  }
}
