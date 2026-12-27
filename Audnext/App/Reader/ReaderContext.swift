import Foundation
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
  let journal: ListeningJournal
  let bookmarks: BookmarkOutbox
  var tab: ReaderTab = .home
  var shelfTab: ShelfScreen.ShelfTab = .books
  var shelfSequence = 0
  var playSequence = 0
  var announcement: String {
    rules.announcement?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }
  var announcementDigest: String { Wire.digest(Data(announcement.utf8)) }
  var hasNewAnnouncement: Bool { !announcement.isEmpty && settings.announcementSeen != announcementDigest }

  func showShelf(_ section: ShelfScreen.ShelfTab) {
    shelfTab = section
    shelfSequence += 1
    tab = .shelf
  }
  var message: String?
  var unread = 0
  var feedbackRevision = 0
  var online = true
  var offlineOnly: Bool
  var refreshing = false
  var active = true
  let network: NetworkState
  @ObservationIgnored private var grace: UIBackgroundTaskIdentifier = .invalid
  @ObservationIgnored private var graceId = ReaderID()

  init(api: ReaderAPI, site: Site, rules: SiteRules, network: NetworkState, offlineOnly: Bool = false) throws {
    self.network = network
    self.offlineOnly = offlineOnly
    self.api = api
    self.site = site
    let files = try DeviceFiles(identity: api.identity)
    settings = ReaderSettings(scope: api.identity.accountKey)
    library = ReaderLibrary(api: api, rules: rules, settings: settings)
    progress = try ProgressQueue(api: api, files: files)
    sessions = try PlaybackSessions(api: api, files: files)
    downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
    journal = ListeningJournal(files: files)
    bookmarks = try BookmarkOutbox(api: api, files: files, downloads: downloads)
    covers = CoverStore(api: api, downloads: downloads, disk: library.cache)
    player = ReaderPlayer(
      api: api,
      sessions: sessions,
      progress: progress,
      output: AudioPlayer(covers: covers),
      downloads: downloads
    )
    player.journal = journal
    bookmarks.journal = journal
    downloads.journal = journal
    library.warm = { [weak self] items in
      guard let self, active, network.unmetered && online else { return }
      covers.prefetch(Array(items.prefix(3)), network: network)
    }
    downloads.networkPolicy(wifiOnly: settings.wifiOnly, available: network.wifi)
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

  var requiresConsent: Bool { site.origin.isLocalHTTP && network.approved != site.origin }

  func start() async {
    network.changed = { [weak self] in
      Task { @MainActor [weak self] in await self?.updateNetwork() }
    }
    await updateNetwork(initial: true)
  }

  func resumeNetwork() async {
    guard active else { return }
    if requiresConsent {
      network.request(site.origin) { [weak self] in await self?.updateNetwork() }
    } else {
      await refresh()
    }
  }

  private func updateNetwork(initial: Bool = false) async {
    guard active else { return }
    let connected = network.online != false && site.permitted
    downloads.networkPolicy(wifiOnly: settings.wifiOnly, available: network.wifi)
    if offlineOnly {
      if connected && network.online == true { await refresh() }
      return
    }
    let changed = online != connected
    online = connected
    progress.connected = connected
    player.networkAvailable = connected
    downloads.connectivity(connected, permitsDownloads: rules.webPlayback && rules.webDownload != false)
    if requiresConsent { player.suspendLocalNetwork() }
    await api.setConnectivity(connected)
    guard active, online == connected, connected else { return }
    if changed { player.reconnect() }
    if initial || changed { await refresh(includeSite: !initial) }
  }

  func refreshUnread() async {
    if let count = try? await api.unreadCount(messages: rules.siteMessages == true) { unread = count }
  }

  func refresh(includeSite: Bool = true, forceHome: Bool = false) async {
    guard active, !refreshing, site.permitted else { return }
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
    async let overview: Void = library.reloadHome(force: forceHome)
    async let account = api.account()
    async let inbox: Void = refreshUnread()
    async let libraries: Void = library.reloadLibraries()
    async let cleanup: Void? = try? sessions.recover()
    do {
      let value = try await account
      guard active else { return }
      library.account = value
      try? AccountVault(store: site.store).update(api.identity.deviceKey, username: value.username, label: rules.name)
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
    await overview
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
    network.changed = nil
    bookmarks.stop()
    async let transfer: Void = downloads.shutdown()
    await player.shutDown()
    await transfer
    await sessions.shutdown()
    endGrace()
    covers.clear()
    await library.close()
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
