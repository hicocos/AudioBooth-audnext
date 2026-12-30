import Foundation
import Observation
import UIKit

enum ReaderTab: Hashable { case home, discover, player, shelf, profile }

@MainActor @Observable
final class ReaderContext {
  let api: ReaderAPI
  let site: Site
  let library: ReaderLibrary
  let lists: ReadingLists
  let player: ReaderPlayer
  let sound = SoundTrace()
  let covers: CoverStore
  let progress: ProgressQueue
  let sessions: PlaybackSessions
  let settings: ReaderSettings
  let downloads: Downloads
  let skips: SkipStore
  let captions: CaptionLibrary
  let journal: ListeningJournal
  let bookmarks: BookmarkOutbox
  var tab: ReaderTab = .home
  var shelfTab: ShelfScreen.ShelfTab = .books
  var shelfSequence = 0
  var playSequence = 0
  @ObservationIgnored private var lastReadingTab: ReaderTab?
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
  @ObservationIgnored private var reachability: Bool?
  @ObservationIgnored private var networkGeneration = ReaderID()
  @ObservationIgnored private var unreadRequest = ReaderID()
  @ObservationIgnored private var pendingHomeRefresh = false
  @ObservationIgnored private var visible = false
  @ObservationIgnored private var presence: ReaderPresence?
  @ObservationIgnored private var presenceTask: Task<Void, Never>?

  init(
    api: ReaderAPI,
    site: Site,
    rules: SiteRules,
    network: NetworkState,
    offlineOnly: Bool = false,
    inventory: DownloadInventory? = nil
  ) throws {
    self.network = network
    self.offlineOnly = offlineOnly
    self.api = api
    self.site = site
    let files = try DeviceFiles(identity: api.identity)
    settings = ReaderSettings(scope: api.identity.accountKey)
    library = ReaderLibrary(api: api, rules: rules, settings: settings)
    progress = try ProgressQueue(api: api, files: files)
    sessions = try PlaybackSessions(api: api, files: files)
    downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress, inventory: inventory)
    lists = ReadingLists(api: api, files: files, downloads: downloads)
    skips = try SkipStore(api: api, files: files)
    captions = CaptionLibrary(files: files)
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
    player.skipStore = skips
    // A lock-screen pause may not trigger a SwiftUI render.
    player.playingChanged = { [weak self] in self?.updatePresence() }
    skips.changed = { [weak self] value, result in
      guard let self, active else { return }
      if player.book?.id == value.itemId { player.skip = value }
      if result == .saved || result == .conflict { downloads.cacheSkipSettings(value) }
      if result == .conflict || result == .local { message = result?.message }
    }
    progress.completed = { [weak self] _ in
      guard let self, active else { return }
      library.changes += 1
      if online { Task { [weak self] in await self?.library.reloadHome(force: true) } }
    }
    if !settings.markCompleted { try? progress.cancelFinishes() }
    player.journal = journal
    player.settings = settings
    player.addSystemBookmark = { [weak self] in self?.addQuickBookmark() }
    player.loadBedtime(from: files)
    bookmarks.journal = journal
    downloads.journal = journal
    library.dropArtwork = { [weak self] in self?.covers.clear() }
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
    player.restoreQueue(from: files, inventory: inventory)
    player.privateLockScreen = settings.privateLockScreen
    player.preferDownloaded = settings.preferDownloaded
    player.switchOnDisconnect = settings.switchOnDisconnect
    player.networkAvailable = !offlineOnly
    player.output.mixWithOthers(settings.mixAudio)
    player.output.setEffects(settings.preset, fast: settings.fastPace)
    player.finishChapter = settings.finishChapter
    player.speed = settings.speed
    player.preference = settings.preference
    player.seekStep = settings.step
    player.supportsFavorites = rules.trackFavorites == true
    player.hearts.saved = { [weak self] in self?.library.tracksChanged += 1 }
    library.trackChange = { [weak self] value, item, track in
      self?.player.hearts.received(value, item: item, track: track)
    }
  }

  var rules: SiteRules { library.rules }

  func setVisible(_ value: Bool) {
    visible = value
    updatePresence()
  }

  private func updatePresence() {
    let enabled = active && online && !offlineOnly && rules.presenceState == true && site.permitted
    let next = enabled ? ReaderPresence(visible: visible, playing: player.state == .playing) : nil
    guard next != presence else { return }
    presenceTask?.cancel()
    presence = next
    guard let next else { return }
    presenceTask = Task { [weak self, api] in
      while !Task.isCancelled && self?.presence == next {
        await api.reportPresence(next)
        guard let delay = next.interval else { return }
        do { try await Task.sleep(for: delay) } catch { return }
      }
    }
  }

  var requiresConsent: Bool { site.origin.isLocalHTTP && network.approved != site.origin }

  func start() async {
    await api.onDenied { [weak self] id in
      guard let self, active else { return }
      library.deny(id)
      downloads.observeDenial(id)
      if player.book?.id == id, player.offline != nil { player.fail(ReaderError.downloadDenied) }
    }
    guard active else { return }
    network.changed = { [weak self] in
      Task { @MainActor [weak self] in await self?.updateNetwork() }
    }
    await updateNetwork(initial: true)
  }

  func resumeNetwork() async {
    guard active else { return }
    if requiresConsent {
      network.request(site.origin) { [weak self] in await self?.updateNetwork() }
    } else if network.online == false {
      message = "iPhone 尚未联网。网络恢复后会自动尝试连接站点。"
    } else if !offlineOnly && !online {
      await updateNetwork()
    } else {
      await refresh()
    }
  }

  private func updateNetwork(initial: Bool = false) async {
    guard active else { return }
    let connected = network.online != false && site.permitted
    if reachability != connected {
      reachability = connected
      networkGeneration = ReaderID()
    }
    let generation = networkGeneration
    if !connected {
      library.suspendRemoteReads()
      downloads.connectivity(false, permitsDownloads: rules.webPlayback && rules.webDownload != false)
    }
    downloads.networkPolicy(wifiOnly: settings.wifiOnly, available: network.wifi)
    if offlineOnly {
      if connected && network.online == true { await refresh() }
      return
    }
    let changed = online != connected
    if !connected {
      online = false
      progress.connected = false
      player.networkAvailable = false
    }
    if requiresConsent { player.suspendLocalNetwork() }
    await api.setConnectivity(connected)
    updatePresence()
    guard active, connected, generation == networkGeneration, network.online != false, site.permitted else { return }
    online = true
    updatePresence()
    progress.connected = true
    player.networkAvailable = true
    downloads.connectivity(true, permitsDownloads: rules.webPlayback && rules.webDownload != false)
    if changed {
      player.reconnect()
      progress.retryAll(immediate: true)
      bookmarks.retry(immediate: true)
    }
    if initial || changed { await refresh(includeSite: !initial) }
  }

  func refreshUnread() async {
    guard online, active else { return }
    let request = ReaderID()
    unreadRequest = request
    let generation = networkGeneration
    if let count = try? await api.unreadCount(messages: rules.siteMessages == true),
      active, online, generation == networkGeneration, request == unreadRequest, !Task.isCancelled
    {
      unread = count
    }
  }

  func refresh(includeSite: Bool = true, forceHome: Bool = false) async {
    guard active, site.permitted else { return }
    if refreshing {
      if forceHome { pendingHomeRefresh = true }
      return
    }
    guard network.online != false else {
      if forceHome { message = "当前离线，请在网络恢复后刷新。" }
      return
    }
    let generation = networkGeneration
    func current() -> Bool {
      active && generation == networkGeneration && network.online != false && site.permitted && !Task.isCancelled
    }
    refreshing = true
    defer {
      refreshing = false
      let force = pendingHomeRefresh
      pendingHomeRefresh = false
      // A reconnect can arrive while an earlier refresh is winding down.
      // Perform one fresh read without racing a second token rotation.
      if active, network.online != false, site.permitted, force || generation != networkGeneration {
        Task { [weak self] in await self?.refresh(forceHome: true) }
      }
    }
    if offlineOnly {
      do {
        let latest = try await site.rules()
        guard current() else { return }
        try await api.reconnect()
        guard active else { return }
        guard network.online != false && site.permitted else {
          await api.setConnectivity(false)
          return
        }
        guard current() else { return }
        library.rules = latest
        try downloads.files.save(latest, as: "site.json")
        progress.connected = true
        online = true
        offlineOnly = false
        player.networkAvailable = true
        player.reconnect()
      } catch {
        if current() { message = ReaderError.message(error) }
        return
      }
    } else if includeSite, let latest = try? await site.rules() {
      guard current() else { return }
      library.rules = latest
      try? downloads.files.save(latest, as: "site.json")
    }
    guard current(), online else { return }
    updatePresence()
    player.supportsFavorites = rules.trackFavorites == true
    if !rules.webPlayback, player.current != nil {
      player.stop()
      message = ReaderError.server(403, "APP_PLAYBACK_REQUIRED").errorDescription
    }
    async let overview: Void = library.reloadHome(force: forceHome)
    async let account = api.account()
    async let inbox: Void = refreshUnread()
    async let libraries: Void = library.reloadLibraries()
    async let cleanup: Void? = try? sessions.recover()
    async let paused: Void = player.refreshPausedPosition()
    do {
      let value = try await account
      guard current() else { return }
      library.account = value
      try? AccountVault(store: site.store).update(api.identity.deviceKey, username: value.username, label: rules.name)
      progress.limit = min(100, max(1, value.limits.syncBatch))
    } catch {
      if current() {
        if (error as? ReaderError)?.removesPreview == true {
          library.account = nil
          await library.restrict(error)
        }
        message = ReaderError.message(error)
      }
    }
    if current() {
      downloads.connectivity(online, permitsDownloads: rules.webPlayback && rules.webDownload != false)
      if let offline = player.offline, online {
        do { try await downloads.renew(offline.version, reserve: false) } catch {
          if downloads.books[offline.version]?.valid != true || !downloads.allowed {
            if player.offline?.version == offline.version { player.fail(error) }
          }
        }
      }
      guard current() else { return }
      await downloads.recoverTransfer()
      guard current() else { return }
      progress.retryAll()
      bookmarks.retry()
      skips.retry()
    }
    await libraries
    await inbox
    _ = await cleanup
    await paused
    await overview
  }

  func play(
    _ entry: PlayRequest,
    then queue: [PlayRequest]? = nil,
    precededBy earlier: [PlayRequest] = [],
    continuingDownload: ReaderID? = nil,
    preview: AlbumPreview? = nil,
    favorites: FavoriteSource? = nil
  ) {
    guard active else { return }
    guard rules.webPlayback else {
      message = ReaderError.server(403, "APP_PLAYBACK_REQUIRED").errorDescription
      return
    }
    if !online, let point = entry.position, entry.download != nil,
      !downloads.hasPosition(point, item: entry.itemId)
    {
      message = "此位置没有可收听的本机音频，请联网或补充下载。"
      return
    }
    if queue != nil || (!player.jumpWithinCurrent(entry) && !player.jumpToQueuedEpisode(entry)) {
      let local = entry.download.flatMap { downloads.books[$0] }
      let card =
        preview ?? local.map { AlbumPreview($0.book, at: downloads.positions[$0.id]?.position.bookMs) }
        ?? library.listening.items.first(where: { $0.id == entry.itemId })?.card
      player.play(
        entry,
        then: queue,
        precededBy: earlier,
        continuingDownload: continuingDownload,
        preview: card,
        favorites: favorites
      )
    }
    if tab != .player { lastReadingTab = tab }
    playSequence += 1
    tab = .player
  }

  func cancelPreparation(_ id: ReaderID) {
    guard active, player.cancelPreparation(id) else { return }
    if let lastReadingTab, tab == .player && !(lastReadingTab == .home && offlineOnly) { tab = lastReadingTab }
  }

  func resumeList(_ list: SavedPlaybackQueue) {
    guard active, player.current == nil, player.savedQueue?.current == list.current else { return }
    var entry = list.current
    if !online {
      guard let copy = downloads.localMatch(entry) else {
        message = "当前选集没有可用的本机副本。"
        return
      }
      // This is an explicit offline selection, independent of the setting
      // for automatically switching an already playing stream.
      entry = entry.onDevice(copy.id)
    }
    play(entry, then: list.following, precededBy: list.preceding ?? [], continuingDownload: list.growingDownload)
  }

  func addQuickBookmark() {
    guard active, !player.awaitingPosition, let book = player.book, let timeline = player.timeline,
      player.current?.itemId == book.id
    else {
      return
    }
    let point = timeline.position(at: player.displayedMs)
    do {
      guard try bookmarks.quick(book: book, point: point) else { return }
      message = "已在 " + ListeningTime.clock(point.bookMs) + " 保存书签" + (online ? "" : "，联网后同步")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch { message = ReaderError.message(error) }
  }

  func openPlayer(resumePaused: Bool) {
    guard active else { return }
    if resumePaused && player.state == .paused && player.resumeChoice == nil && !player.interruptionResume {
      player.resume()
    }
    if tab != .player { lastReadingTab = tab }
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
    let wasReporting = presence != nil
    active = false
    updatePresence()
    // Switching a remembered profile can leave the old login valid.
    if wasReporting { Task { [api] in await api.reportPresence(.idle) } }
    network.changed = nil
    bookmarks.stop()
    skips.close()
    async let transfer: Void = downloads.shutdown()
    await player.shutDown()
    await transfer
    await sessions.shutdown()
    endGrace()
    covers.clear()
    await library.close()
  }
}
