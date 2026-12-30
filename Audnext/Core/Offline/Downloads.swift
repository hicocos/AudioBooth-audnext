import Foundation
import Observation

/// Transfers are serial so a reader with one download slot can queue a
/// library. Partial files survive cancellation and are validated on resume.
@MainActor @Observable
final class Downloads {
  var journal: ListeningJournal?
  @ObservationIgnored var availabilityChanged: (@MainActor (ReaderID, Int?) -> Void)?
  let api: ReaderAPI
  let files: DeviceFiles
  let audio: AudioFiles
  let sessions: PlaybackSessions
  let progress: ProgressQueue
  private(set) var books: [ReaderID: OfflineBook] = [:] { didSet { orderCache.removeAll() } }
  @ObservationIgnored private var orderCache: [DownloadSort: [OfflineBook]] = [:]
  private(set) var positions: [ReaderID: LocalResume] = [:]
  private(set) var active: ReaderID? { didSet { orderCache.removeAll() } }
  private(set) var transferTrack: Int?
  private(set) var transferBytes: Int64?
  private(set) var bytesPerSecond: Int64?
  @ObservationIgnored private var meter = TransferMeter()
  private(set) var waiting: [ReaderID] = [] { didSet { orderCache.removeAll() } }
  private(set) var problems: [ReaderID: String] = [:]
  private(set) var busy: Set<ReaderID> = []
  private(set) var damaged = false
  private(set) var connected = true
  private(set) var allowed = true
  private(set) var wifiOnly = false
  private(set) var wifiAvailable = false
  var needsWiFi: Bool { wifiOnly && !wifiAvailable }
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private var shuttingDown = false
  @ObservationIgnored private var inBackground = false
  @ObservationIgnored private var releasing: Task<Void, Error>?
  @ObservationIgnored private var releaseRetry: Task<Void, Never>?
  @ObservationIgnored private var releaseAttempts = 0
  @ObservationIgnored private var waitingForStartup: [ReaderID] = []
  private var retries: [ReaderID: Task<Void, Never>] = [:]
  @ObservationIgnored private var attempts: [ReaderID: Int] = [:]
  @ObservationIgnored private var invalidations: [ReaderID: ReaderID] = [:]
  private var registering: [ReaderID: ReaderID] = [:]
  private var pausedRegistrations: Set<ReaderID> = []
  var canPauseAll: Bool {
    !waiting.isEmpty || !waitingForStartup.isEmpty || active != nil
      || registering.keys.contains { !pausedRegistrations.contains($0) }
  }
  private let releaseFile = "download-release.json"
  private let queueFile = DownloadInventory.queueFile

  init(
    api: ReaderAPI,
    files: DeviceFiles,
    sessions: PlaybackSessions,
    progress: ProgressQueue,
    inventory: DownloadInventory? = nil
  ) throws {
    self.api = api
    self.files = files
    self.sessions = sessions
    self.progress = progress
    audio = AudioFiles(files)
    let snapshot = try inventory ?? DownloadInventory(files: files, identity: api.identity)
    guard snapshot.owner == api.identity.deviceKey, snapshot.folder == files.folder else {
      throw ReaderError.invalidSession
    }
    books = snapshot.books
    positions = snapshot.positions
    waitingForStartup = snapshot.waitingForStartup
    damaged = snapshot.damaged

  }

  // Record intent before starting a transfer. A manual pause removes it,
  // while losing connectivity retains the same place in the queue.
  private func saveQueue() {
    restorePendingTransfers()
    var next = waiting
    if let active, worker?.isCancelled != true, !next.contains(active) { next.insert(active, at: 0) }
    do {
      if next.isEmpty { try files.remove(queueFile) } else { try files.save(next, as: queueFile) }
    } catch { damaged = true }
  }

  var ordered: [OfflineBook] { ordered(by: .recent) }

  /// Only the active row and total observe live byte counts. Publishing an
  /// entire inventory mutation twice a second would also invalidate search,
  /// sorting, the shelf and every visible download permission indicator.
  func displayedBytes(_ copy: OfflineBook) -> Int64 {
    guard active == copy.id, let transferBytes else { return copy.downloaded }
    return min(copy.targetBytes, max(copy.downloaded, transferBytes))
  }

  func ordered(by sort: DownloadSort) -> [OfflineBook] {
    // Read the observed inputs even on a cache hit, so a newly presented
    // screen still tracks inventory, priority changes and the active row.
    let copies = books
    let active = active
    let queued = waiting
    if let cached = orderCache[sort] { return cached }
    let order = Dictionary(queued.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
    let sorted = copies.values.sorted {
      if $0.id == active { return $1.id != active }
      if $1.id == active { return false }
      let left = order[$0.id] ?? Int.max
      let right = order[$1.id] ?? Int.max
      if left != right { return left < right }
      return sort.precedes($0, $1)
    }
    orderCache[sort] = sorted
    return sorted
  }

  func state(_ copy: OfflineBook) -> String {
    if active == copy.id {
      if copy.status == .ready { return "正在准备离线同步" }
      if let transferTrack {
        if copy.selection != nil { return "正在下载 · 专辑第 \(transferTrack) 集" }
        return "正在下载 · 第 \(transferTrack) / \(copy.manifest.files.count) 轨"
      }
      return "正在检查下载"
    }
    if waiting.contains(copy.id) {
      if !allowed { return "站点已暂停下载" }
      if !connected { return "等待联网" }
      if needsWiFi { return "等待 Wi-Fi" }
      if retries[copy.id] != nil { return "稍后自动重试" }
      return "等待下载"
    }
    if busy.contains(copy.id) { return "正在检查" }
    return copy.label
  }

  private func store(_ copy: OfflineBook) throws {
    try files.save(copy, as: copy.file)
    books[copy.id] = copy
  }

  enum EnqueueResult: Sendable {
    case queued, paused, available
    func message(count: Int? = nil) -> String {
      switch self {
      case .queued: count.map { "已加入下载队列 · \($0) 集" } ?? "已加入下载队列。"
      case .paused: "下载已暂停，可在「本机下载」中继续。"
      case .available: "所选音频已下载。"
      }
    }
  }

  @discardableResult
  func enqueue(_ book: BookDetail, tracks: Set<ReaderID>? = nil) async throws -> EnqueueResult {
    guard allowed, let version = book.mediaVersionId else { throw ReaderError.downloadDenied }
    guard connected, !shuttingDown else { throw ReaderError.network }
    guard book.canPlay, book.permissions.download else { throw ReaderError.downloadDenied }
    guard active != version, !waiting.contains(version), busy.insert(version).inserted else {
      throw ReaderError.explanation("这本书正在处理，暂停或完成后可继续添加。")
    }
    defer { busy.remove(version) }
    if var copy = books[version] {
      guard copy.book.id == book.id, copy.manifest.timeline == book.timeline else { throw ReaderError.mediaChanged }
      if copy.status == .changed || copy.status == .revoked { try copy.authorize() }
      if copy.selection != nil {
        guard copy.status != .damaged else { throw ReaderError.damagedAudio }
        try copy.choose(tracks)
        try store(copy)
      }
      if copy.status == .ready {
        try copy.authorize()
        return .available
      }
    } else {
      registering[version] = book.id
      defer {
        registering[version] = nil
        pausedRegistrations.remove(version)
      }
      let token = invalidations[version]
      let manifest = try await api.downloadManifest(for: book)
      try Task.checkCancellation()
      guard !shuttingDown else { throw CancellationError() }
      guard allowed, token == invalidations[version] else { throw ReaderError.downloadDenied }
      var copy = OfflineBook(
        book: book,
        manifest: manifest,
        checkedAt: Date(),
        status: .incomplete,
        downloaded: 0,
        total: try manifest.validate(for: book)
      )
      if tracks != nil { try copy.choose(tracks) }
      try store(copy)
      // The user may have paused while the manifest was in flight. Keep
      // the chosen ordinals without initiating or scheduling any transfer.
      if pausedRegistrations.contains(version) { return .paused }
    }
    resume(version)
    return .queued
  }

  func resume(_ version: ReaderID) {
    if registering[version] != nil { pausedRegistrations.remove(version); return }
    guard !shuttingDown, let copy = books[version], copy.status == .incomplete || copy.status == .damaged,
      active != version || (worker?.isCancelled == true && !busy.contains(version)),
      !waiting.contains(version)
    else { return }
    problems[version] = nil
    waiting.append(version)
    saveQueue()
    pump()
  }

  func prioritize(_ version: ReaderID) {
    guard !shuttingDown, version != active, let index = waiting.firstIndex(of: version), index > 0 else { return }
    waiting.remove(at: index)
    waiting.insert(version, at: 0)
    saveQueue()
    pump()
  }

  func resumeAll() {
    guard !shuttingDown else { return }
    pausedRegistrations.removeAll()
    restorePendingTransfers()
    var known = Set(waiting)
    for copy in ordered
    where (copy.status == .incomplete || copy.status == .damaged)
      && (copy.id != active || worker?.isCancelled == true) && !busy.contains(copy.id) && known.insert(copy.id).inserted
    {
      problems[copy.id] = nil
      waiting.append(copy.id)
    }
    saveQueue()
    pump()
  }

  func pauseAll() {
    pausedRegistrations.formUnion(registering.keys)
    waiting = []
    waitingForStartup = []
    attempts.removeAll()
    for task in retries.values { task.cancel() }
    retries.removeAll()
    worker?.cancel()
    saveQueue()
  }

  private func pump() {
    guard !shuttingDown, !inBackground, connected, allowed, !needsWiFi, releaseRetry == nil,
      active == nil, !waiting.isEmpty
    else { return }
    guard let index = waiting.firstIndex(where: { retries[$0] == nil }) else { return }
    let version = waiting.remove(at: index)
    active = version
    worker = Task { [weak self] in
      guard let self else { return }
      await transfer(version)
      active = nil
      transferTrack = nil
      transferBytes = nil
      bytesPerSecond = nil
      worker = nil
      if books[version]?.status == .ready { waiting.removeAll { $0 == version } }
      if !waiting.contains(version) { attempts[version] = nil }
      saveQueue()
      pump()
    }
  }

  func pause(_ version: ReaderID) {
    if registering[version] != nil { pausedRegistrations.insert(version) }
    waitingForStartup.removeAll { $0 == version }
    waiting.removeAll { $0 == version }
    retries.removeValue(forKey: version)?.cancel()
    attempts[version] = nil
    if active == version { worker?.cancel() }
    saveQueue()
  }

  /// URLSession's ephemeral transfers cannot survive iOS process suspension.
  /// Keep the partial file, and give the slot release a short grace period.
  func enterBackground() -> Task<Void, Never>? {
    inBackground = true
    suspendTransfer()
    saveQueue()
    return worker
  }

  func enterForeground() {
    inBackground = false
    pump()
  }

  func shutdown() async {
    shuttingDown = true
    releaseRetry?.cancel()
    releaseRetry = nil
    // Switching readers suspends work. Only explicit pauses remove intent.
    restorePendingTransfers()
    for task in retries.values { task.cancel() }
    retries.removeAll()
    suspendTransfer()
    saveQueue()
    await worker?.value
  }

  func networkPolicy(wifiOnly: Bool, available: Bool? = nil) {
    let changed = self.wifiOnly != wifiOnly
    self.wifiOnly = wifiOnly
    if let available { wifiAvailable = available }
    // Restart in-flight requests with the correct cellular flag, even when
    // the current route is still Wi-Fi and the next network change is later.
    if changed || needsWiFi {
      suspendTransfer()
    }
    pump()
  }

  private func suspendTransfer() {
    if let active, !waiting.contains(active), worker?.isCancelled != true { waiting.insert(active, at: 0) }
    worker?.cancel()
  }

  func connectivity(_ online: Bool, permitsDownloads: Bool) {
    connected = online
    allowed = permitsDownloads
    restorePendingTransfers()
    if !online || !allowed {
      suspendTransfer()
    } else {
      pump()
    }
  }

  private func restorePendingTransfers() {
    guard !waitingForStartup.isEmpty else { return }
    var known = Set(waiting)
    waiting.append(contentsOf: waitingForStartup.filter { $0 != active && known.insert($0).inserted })
    waitingForStartup = []
  }

  func remove(_ version: ReaderID) async throws {
    guard !shuttingDown, let saved = books[version], busy.insert(version).inserted else { return }
    defer { busy.remove(version) }
    pause(version)
    invalidations[version] = ReaderID()
    if active == version { await worker?.value }
    try progress.retireOffline(saved.sync)
    try await audio.remove(version)
    try files.remove(saved.file)
    try files.remove(saved.resumeFile)
    try files.remove(saved.coverFile)
    try files.remove(saved.marksFile)
    try? files.remove(saved.checkpointFile)
    books[version] = nil
    positions[version] = nil
    problems[version] = nil
  }

  private func trackChanged(_ sample: AudioFiles.Sample, in original: OfflineBook) {
    guard let transfer = original.transferId, var live = books[original.id], live.transferId == transfer,
      live.status == .incomplete
    else { return }
    let wasReady = original.selection?.ready.contains(sample.track) == true
    do {
      if sample.replacing, wasReady {
        // A previously completed file no longer verified. Do not expose it
        // as playable while it is being replaced or after cancellation.
        live.selection?.ready.remove(sample.track)
        live.downloaded = max(0, live.downloaded - live.manifest.files[sample.track - 1].lengthBytes)
        books[live.id] = live
        try store(live)
      } else if sample.verified, live.selection?.ready.contains(sample.track) != true {
        try live.promote(sample.track, bytes: sample.bytes)
        if wasReady, let ready = live.selection?.ready {
          // On a repair the running transfer count excludes all the later
          // files that were already on disk. Persist those bytes too, or a
          // cold launch could reject the entire inventory as inconsistent.
          live.downloaded = max(live.downloaded, try DownloadSelection.size(ready, in: live.manifest))
        }
        books[live.id] = live
        availabilityChanged?(live.id, sample.track)
        if wasReady {
          try store(live)
        } else {
          let marker = DownloadCheckpoint(transfer: transfer, through: sample.track, bytes: sample.bytes)
          try files.save(marker, as: live.checkpointFile)
        }
      }
    } catch { damaged = true }
  }

  private func transfer(_ version: ReaderID) async {
    // A partial batch may have stopped after a later file was verified.
    // Flush the tail once, including after a successful repair.
    defer { if !shuttingDown { availabilityChanged?(version, nil) } }
    do {
      try Task.checkCancellation()
      do { try await releasePrevious() } catch {
        // The previous release says nothing about this book's own rights.
        if !Task.isCancelled {
          problems[version] = ReaderError.message(error)
          if let failure = error as? ReaderError { retryDownload(version, after: failure) }
        }
        return
      }
      let copy = try await authorizedCopy(version, beginningTransfer: true)
      // The server reserves download capacity on the first media request.
      // Save the version before it can grant a range, including after a crash.
      try files.save(version, as: releaseFile)
      meter = TransferMeter()
      do {
        try await audio.transfer(copy.manifest, api: api, wifiOnly: wifiOnly, selection: copy.selection) {
          [weak self] received in
          guard let self, active == version else { return }
          if received.verified || received.replacing { trackChanged(received, in: copy) }
          guard meter.sample(received) else { return }
          transferTrack = received.track
          bytesPerSecond = meter.bytesPerSecond
          transferBytes = received.bytes
        }
      } catch {
        // An interrupted expansion leaves existing, fully verified tracks
        // playable. A .part file never becomes an eligible track.
        if var saved = books[version], saved.status == .incomplete || saved.status == .damaged {
          if (error as? ReaderError) == .damagedAudio, let sample = meter.last, !sample.verified,
            let plan = saved.selection, plan.requested.contains(sample.track), !plan.ready.contains(sample.track),
            let good = try? DownloadSelection.size(plan.ready, in: saved.manifest)
          {
            // A bad final hash discards the .part file. Do not count those
            // bytes or lock the other verified episodes in the same batch.
            saved.status = .damaged
            saved.damagedTracks = (saved.damagedTracks ?? []).union([sample.track])
            saved.downloaded = good
          } else if let selection = saved.selection {
            if let minimum = try? DownloadSelection.size(selection.ready, in: saved.manifest) {
              saved.downloaded = max(minimum, meter.last?.bytes ?? saved.downloaded)
            }
          } else if let sample = meter.last {
            saved.downloaded = (error as? ReaderError) == .damagedAudio ? 0 : sample.bytes
          }
          books[version] = saved
        }
        transferBytes = nil
        try? await releasePrevious()
        throw error
      }
      books[version]?.downloaded = copy.targetBytes
      transferBytes = nil
      bytesPerSecond = nil
      try? await releasePrevious()
      try Task.checkCancellation()
      guard var ready = books[version], ready.status == .incomplete || ready.status == .damaged else { return }
      ready.finishTransfer()
      try store(ready)
      try? files.remove(ready.checkpointFile)
      await cacheCompanions(ready)
      try Task.checkCancellation()
      try await prepareSync(version)
    } catch {
      if var copy = books[version] {
        copy.transferId = nil
        do {
          try store(copy)
          try? files.remove(copy.checkpointFile)
        } catch { damaged = true }
      }
      if !Task.isCancelled {
        flag(error, version: version)
        if books[version]?.status == .ready {
          problems[version] = "下载已完成，尚未准备好离线进度同步。可在联网后重试。"
        } else if let failure = error as? ReaderError {
          retryDownload(version, after: failure)
        }
      }
    }
  }

  private func retryDownload(_ version: ReaderID, after failure: ReaderError) {
    let count = attempts[version, default: 0]
    guard !shuttingDown, count < 3, failure.canRetry || failure.retryDelay != nil,
      retries[version] == nil, !waiting.contains(version)
    else { return }
    attempts[version] = count + 1
    let delay = failure.retryDelay ?? (5 << count)
    waiting.append(version)
    retries[version] = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, !Task.isCancelled, !shuttingDown else { return }
      retries[version] = nil
      problems[version] = nil
      pump()
    }
  }

  func recoverTransfer() async {
    guard active == nil, connected, !shuttingDown, releaseRetry == nil else { return }
    try? await releasePrevious()
    pump()
  }

  private func releasePrevious() async throws {
    if let releasing { return try await releasing.value }
    guard let version: ReaderID = try files.load(releaseFile) else { return }
    let task = Task {
      defer { releasing = nil }
      do { try await api.releaseDownload(version) } catch ReaderError.server(404, _, _)
      { /* The old reservation is gone. */  } catch let failure as ReaderError {
        scheduleReleaseRetry(failure)
        throw failure
      }
      try files.remove(releaseFile)
      releaseRetry?.cancel()
      releaseRetry = nil
      releaseAttempts = 0
    }
    releasing = task
    try await task.value
  }

  private func scheduleReleaseRetry(_ failure: ReaderError) {
    guard !shuttingDown, connected, releaseRetry == nil, failure.canRetry || failure.retryDelay != nil else { return }
    let delay = failure.retryDelay ?? min(120, 5 << min(5, releaseAttempts))
    releaseAttempts += 1
    releaseRetry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      releaseRetry = nil
      if active != nil { scheduleReleaseRetry(.network) } else { await recoverTransfer() }
    }
  }

  /// Only an explicit denial from the book endpoint invalidates a local
  /// grant this way. A timeout, quota response or failed page is unrelated.
  func observeDenial(_ id: ReaderID) {
    guard !shuttingDown else { return }
    for (version, item) in registering where item == id { invalidations[version] = ReaderID() }
    for copy in books.values where copy.book.id == id {
      if active == copy.id || waiting.contains(copy.id) { pause(copy.id) }
      flag(ReaderError.downloadDenied, version: copy.id)
    }
  }

  /// A later offline launch may never revive an edition after an explicit
  /// change of rights or replacement of the server's current audio.
  func observePermissions(_ book: BookDetail) {
    guard !shuttingDown else { return }
    // An initial manifest may still be in flight and have no inventory row.
    for (version, item) in registering where item == book.id {
      if book.mediaVersionId != version || !book.permissions.download || !book.permissions.play {
        invalidations[version] = ReaderID()
      }
    }
    for copy in books.values where copy.book.id == book.id {
      let failure: ReaderError
      if let version = book.mediaVersionId, version != copy.id {
        failure = .mediaChanged
      } else if !book.permissions.download || !book.permissions.play {
        failure = .downloadDenied
      } else {
        continue
      }
      if active == copy.id || waiting.contains(copy.id) { pause(copy.id) }
      flag(failure, version: copy.id)
    }
  }

  private func flag(_ error: Error, version: ReaderID, damagedTracks: Set<Int> = []) {
    guard var copy = books[version] else { return }
    if let failure = error as? ReaderError {
      switch failure {
      case .downloadDenied, .loginRequired, .server(403, _, _), .server(404, _, _), .server(410, _, _):
        copy.status = .revoked
      case .mediaChanged, .server(409, "MEDIA_VERSION_CHANGED", _): copy.status = .changed
      case .damagedAudio:
        guard copy.status != .revoked, copy.status != .changed else { return }
        if damagedTracks.isEmpty {
          copy.status = .damaged
        } else {
          do {
            try copy.isolateDamage(damagedTracks)
          } catch {
            // A changed or inconsistent inventory cannot prove any other
            // track is ready. Keep the conservative, whole-album behavior.
            copy.status = .damaged
            copy.damagedTracks = nil
          }
        }
      default: break
      }
      if copy.status == .revoked || copy.status == .changed || copy.status == .damaged {
        invalidations[version] = ReaderID()
      }
    }
    problems[version] =
      (error as? ReaderError) == .damagedAudio
      ? copy.repairDescription ?? ReaderError.message(error) : ReaderError.message(error)
    books[version] = copy
    do { try files.save(copy, as: copy.file) } catch { damaged = true }
  }

  /// Re-read the live record after suspension. A newer denial, replacement
  /// or removal takes precedence over an earlier successful HTTP response.
  private func currentCopy(_ version: ReaderID, since token: ReaderID?) throws -> OfflineBook {
    try Task.checkCancellation()
    guard !shuttingDown, let copy = books[version] else { throw CancellationError() }
    guard allowed else { throw ReaderError.downloadDenied }
    guard token == invalidations[version] else {
      try copy.authorize()
      throw CancellationError()
    }
    return copy
  }

  /// Only a network outage may fall back to an existing, unexpired grant.
  /// A denial or edition change must survive a subsequent offline launch.
  @discardableResult
  private func authorizedCopy(_ version: ReaderID, beginningTransfer: Bool = false) async throws -> OfflineBook {
    guard let original = books[version] else { throw ReaderError.unavailable }
    let token = invalidations[version]
    do {
      guard allowed else { throw ReaderError.downloadDenied }
      guard connected else { throw ReaderError.network }
      let current = try await api.book(original.book.id)
      guard current.mediaVersionId == version else { throw ReaderError.mediaChanged }
      let grant = try await api.downloadManifest(for: current)
      guard grant.compatible(with: original.manifest) else { throw ReaderError.mediaChanged }
      var copy = try currentCopy(version, since: token)
      copy.book = current
      copy.manifest = grant
      copy.addedAt = copy.added
      copy.checkedAt = Date()
      if beginningTransfer {
        copy.transferId = copy.status == .incomplete && copy.manifest.files.count > 1 ? ReaderID() : nil
      }
      if copy.status == .revoked || copy.status == .changed {
        let complete = copy.selection.map { $0.ready == $0.requested } ?? true
        if copy.damagedTracks != nil {
          copy.status = .damaged
        } else {
          copy.status = complete && copy.downloaded == copy.targetBytes ? .ready : .incomplete
        }
      }
      try store(copy)
      problems[version] = nil
      return copy
    } catch {
      if !Task.isCancelled && token == invalidations[version] { flag(error, version: version) }
      throw error
    }
  }

  func renew(_ version: ReaderID, reserve: Bool = true) async throws {
    guard busy.insert(version).inserted else { return }
    defer { busy.remove(version) }
    let saved = try await authorizedCopy(version)
    if saved.status == .ready && reserve { try await prepareSync(version) }
  }

  /// A deliberate local inspection always re-reads the bytes. It never
  /// renews a grant, reserves playback or fetches a missing audio file.
  func inspect(_ version: ReaderID, report: (Int, Int) throws -> Void) async throws {
    guard !shuttingDown, active != version, !waiting.contains(version),
      let saved = books[version], busy.insert(version).inserted
    else { throw ReaderError.explanation("记录已变化或正在使用，已跳过。") }
    defer { busy.remove(version) }
    let token = invalidations[version]
    let count = saved.selection?.ready.count ?? saved.manifest.files.count
    func check() throws {
      let live = try currentCopy(version, since: token)
      try live.authorize()
      guard active != version, !waiting.contains(version), live.selection == saved.selection else {
        throw ReaderError.explanation("正在下载，已跳过。")
      }
    }
    try check()
    try report(0, count)
    var finished = 0
    var failed = Set<Int>()
    defer {
      // Include every failure discovered before an explicit stop, while
      // giving a concurrent denial or edition change priority.
      if !failed.isEmpty, !shuttingDown, invalidations[version] == token,
        books[version]?.selection == saved.selection
      {
        flag(ReaderError.damagedAudio, version: version, damagedTracks: failed)
      }
    }
    for (index, entry) in saved.manifest.files.enumerated() {
      if let plan = saved.selection, !plan.ready.contains(index + 1) { continue }
      try check()
      do {
        _ = try await audio.verifiedURL(entry, version: version, force: true)
      } catch ReaderError.damagedAudio {
        try check()
        failed.insert(index + 1)
      }
      try check()
      finished += 1
      try report(finished, count)
    }
    if !failed.isEmpty || saved.damagedTracks != nil { throw ReaderError.damagedAudio }
  }

  private func canSync(_ copy: OfflineBook) -> Bool {
    guard let lease = copy.sync, lease.syncDeadlineAt > Date() else { return false }
    if let branch = progress.branches[lease.branchId] {
      return !branch.finished && !branch.archived && branch.mode == .progress
    }
    return true
  }

  private func prepareSync(_ version: ReaderID, at point: Position? = nil) async throws {
    guard var copy = books[version], copy.valid, !canSync(copy) else { return }
    guard connected, !shuttingDown else { throw ReaderError.network }
    let command = CreatePlayback(
      device: api.identity.deviceId,
      item: copy.book.id,
      timeline: copy.manifest.timeline,
      startMs: point?.bookMs ?? positions[version]?.position.bookMs,
      mode: .automatic
    )
    let lease = try await sessions.reserveForOffline(command)
    try Task.checkCancellation()
    guard let latest = books[version], latest.valid, allowed, !shuttingDown else { return }
    copy = latest
    try progress.retireOffline(copy.sync)
    copy.sync = lease
    try store(copy)
  }

  func savePosition(_ point: Position, synced: Bool) throws {
    guard let copy = books[point.mediaVersionId], copy.manifest.timeline.contains(point) else {
      throw ReaderError.invalidResponse
    }
    let value = LocalResume(position: point, updatedAt: Date(), localOnly: !synced)
    try files.save(value, as: copy.resumeFile)
    positions[copy.id] = value
  }

  /// A resolved branch may still drain listening time, but must no longer
  /// be the source of a stale resume position on the next offline launch.
  func adoptResolution(_ result: Resolution, for lease: PlaybackLease) throws {
    guard !shuttingDown, result.branchMode == .historyOnly, result.progress.itemId == lease.itemId,
      let copy = books[lease.mediaVersionId], copy.sync?.branchId == lease.branchId,
      positions[copy.id]?.localOnly != true
    else { return }
    let layout = copy.manifest.timeline
    let point = result.progress.position ?? layout.position(at: 0)
    guard layout.contains(point) else { return }
    try savePosition(point, synced: true)
  }

  func start(
    _ version: ReaderID,
    at requested: Position? = nil,
    decision: OfflineResumeChoice.Decision? = nil
  ) async throws -> OfflineStart {
    guard var copy = books[version], busy.insert(version).inserted else { throw ReaderError.unavailable }
    defer { busy.remove(version) }
    guard allowed else { throw ReaderError.downloadDenied }
    // Recheck an expired grant online before rejecting a saved queue entry.
    // On network failure the original grant still has to pass authorize().
    if !connected || !copy.hasLocalAudio { try copy.authorize() }
    let layout = copy.manifest.timeline
    let token = invalidations[version]
    let local = positions[version]
    let localOnly = local?.localOnly == true && requested == nil
    var position = requested ?? local?.position ?? copy.sync?.startPosition ?? layout.position(at: 0)
    if requested == nil, copy.selection != nil {
      position = try copy.selectedResume(local?.position)
    }
    var maySync = !localOnly
    guard decision == nil || connected else { throw ReaderError.network }
    if connected {
      do {
        copy = try await authorizedCopy(version)
        let item = copy.book.id
        async let skipRead = try? api.skipSettings(item: item)
        if let lease = copy.sync { await progress.flush(lease.branchId) }
        let pending = progress.pendingBranches.contains {
          $0.lease.itemId == copy.book.id && !$0.archived && $0.mode == .progress
        }
        var expectedRevision: Int64?
        if !pending {
          let remote = try await api.progress(copy.book.id)
          copy = try currentCopy(version, since: token)
          if requested == nil {
            let point = remote.position ?? layout.position(at: 0)
            guard layout.contains(point) else { throw ReaderError.server(409, "RESUME_POSITION_REQUIRED") }
            // A sparse download can lack the track another device is
            // playing. Never silently replace that progress with track one.
            let missing =
              copy.selection != nil && remote.position != nil && !copy.includes(layout.track(at: point.bookMs))
            if localOnly || missing {
              position = try resolvePosition(
                for: copy.book.id,
                local: position,
                remote: remote,
                point: point,
                decision: decision
              )
              maySync = true
              expectedRevision = remote.revision
            } else if remote.position != nil || remote.revision > 0 {
              position = copy.selection != nil ? try copy.selectedResume(point) : point
            }
          }
          if let lease = copy.sync,
            (progress.branches[lease.branchId]?.base ?? lease.initialBaseRevision) != remote.revision
          {
            try progress.retireOffline(lease)
            copy.sync = nil
            try store(copy)
          }
        } else if !canSync(copy) {
          maySync = false
        }
        guard copy.includes(layout.track(at: position.bookMs)) else { throw ReaderError.missingTrack }
        if maySync, !canSync(copy) {
          try? await prepareSync(version, at: position)
          copy = books[version] ?? copy
          if let expectedRevision, let lease = copy.sync, canSync(copy), lease.initialBaseRevision != expectedRevision {
            // A second device moved between the reader's choice and creation.
            throw ReaderError.server(409, "REVISION_MISMATCH")
          }
        }
        if let settings = await skipRead {
          copy = try currentCopy(version, since: token)
          if settings.revision >= (copy.skip?.revision ?? 0) {
            copy.skip = settings
            try store(copy)
          }
        }
      } catch let failure as ReaderError where failure.permitsOfflineFallback {
        guard decision == nil else { throw failure }
        try copy.authorize()
      }
    }
    copy = try currentCopy(version, since: token)
    try copy.authorize()
    guard layout.contains(position) else { throw ReaderError.mediaChanged }
    if position.bookMs >= layout.durationMs { position = layout.position(at: 0) }
    guard copy.includes(layout.track(at: position.bookMs)) else { throw ReaderError.missingTrack }
    return OfflineStart(
      version: version,
      book: copy.book,
      position: position,
      sync: maySync && canSync(copy) ? copy.sync : nil,
      skip: copy.skip,
      expires: copy.expires
    )
  }

  private func resolvePosition(
    for item: ReaderID,
    local: Position,
    remote: ReadingProgress,
    point: Position,
    decision: OfflineResumeChoice.Decision?
  ) throws -> Position {
    if remote.position == nil && remote.revision == 0 { return local }
    if local == point { return point }
    let choice = OfflineResumeChoice(item: item, local: local, remote: point, revision: remote.revision)
    guard let decision, decision.choice == choice else { throw choice }
    return decision.useLocal ? local : point
  }

  func file(_ version: ReaderID, track: Track, preloading: Bool = false) async throws -> URL {
    guard let copy = books[version], allowed else { throw ReaderError.downloadDenied }
    try copy.authorize()
    guard track.ordinal > 0, track.ordinal <= copy.manifest.files.count else { throw ReaderError.mediaChanged }
    guard copy.includes(track) else { throw ReaderError.missingTrack }
    let entry = copy.manifest.files[track.ordinal - 1]
    guard entry.trackIds == [track.id] else { throw ReaderError.mediaChanged }
    let token = invalidations[version]
    do {
      let url = try await audio.verifiedURL(entry, version: version)
      let current = try currentCopy(version, since: token)
      try current.authorize()
      guard current.includes(track) else { throw ReaderError.missingTrack }
      return url
    } catch {
      // A damaged upcoming track cannot interrupt a different, verified
      // track. Verify it again if the reader actually reaches that file.
      if !Task.isCancelled && !preloading && token == invalidations[version] {
        flag(error, version: version, damagedTracks: [track.ordinal])
      }
      throw error
    }
  }
}

extension Downloads {
  private func cacheCompanions(_ copy: OfflineBook) async {
    if let status = try? await api.completion(copy.book.id), !Task.isCancelled,
      var current = books[copy.id], current.valid
    {
      current.completionRevision = status.revision
      try? store(current)
      progress.observeCompletion(status)
    }
    if let cover = copy.book.cover, let data = try? await api.cover(cover, size: 480),
      data.count <= 2 * 1024 * 1024, !Task.isCancelled
    {
      try? files.save(data, as: copy.coverFile)
    }
    if let snapshot = try? await api.bookmarkSnapshot(for: copy.book.id), !Task.isCancelled {
      journal?.index(
        snapshot,
        item: copy.book.id,
        title: copy.book.title,
        timeline: copy.manifest.timeline,
        complete: true
      )
      cacheBookmarks(snapshot, for: copy.id)
    }
    if let skip = try? await api.skipSettings(item: copy.book.id), !Task.isCancelled,
      var current = books[copy.id]
    {
      current.skip = skip
      try? store(current)
    }
  }

  func storedCover(_ cover: Cover) async -> Data? {
    guard !shuttingDown, allowed else { return nil }
    let indexed = books[cover.mediaVersionId]
    let match =
      indexed?.book.cover == cover && indexed?.valid == true
      ? indexed : books.values.first { $0.book.cover == cover && $0.valid }
    guard let copy = match else { return nil }
    let data = await files.readCompanion(Data.self, named: copy.coverFile)
    guard !Task.isCancelled, !shuttingDown, allowed, let latest = books[copy.id],
      latest.book.cover == cover, latest.valid
    else { return nil }
    return data
  }

  func cacheBookmarks(_ marks: [Bookmark], for version: ReaderID, complete: Bool = true) {
    guard allowed, let copy = books[version], copy.valid else { return }
    var current = marks.filter { $0.itemId == copy.book.id && copy.manifest.timeline.contains($0.position) }
    if !complete {
      let received = Set(current.map(\.id))
      current.append(contentsOf: storedBookmarks(version).filter { !received.contains($0.id) })
    }
    try? files.save(current, as: copy.marksFile)
  }

  func cacheSkipSettings(_ value: SkipSettings) {
    for var copy in books.values where copy.book.id == value.itemId && copy.valid {
      if let previous = copy.skip, previous.revision >= value.revision { continue }
      copy.skip = value
      try? store(copy)
    }
  }

  func storedBookmarks(_ version: ReaderID) -> [Bookmark] {
    guard allowed, let copy = books[version], copy.valid else { return [] }
    return (try? files.load(copy.marksFile)) ?? []
  }
}

extension Downloads {
  func localMatch(_ entry: PlayRequest) -> OfflineBook? {
    guard allowed else { return nil }
    if let expected = entry.download ?? entry.selection?.version ?? entry.position?.mediaVersionId {
      guard let copy = books[expected], copy.book.id == entry.itemId, copy.valid else { return nil }
      if let point = entry.position {
        guard point.mediaVersionId == expected, hasPosition(point, item: entry.itemId),
          entry.selection == nil || entry.selection?.track.id == point.trackId
        else { return nil }
      }
      if entry.selection != nil || entry.download == nil { return copy.covers(entry) ? copy : nil }
      return copy
    }
    // Without a known edition, never guess between multiple local versions.
    var found: OfflineBook?
    for copy in books.values where copy.book.id == entry.itemId && copy.valid && copy.covers(entry) {
      if found != nil { return nil }
      found = copy
    }
    return found
  }

  func continueLocally(
    lease: PlaybackLease,
    point: Position,
    timeline: Timeline,
    skip: SkipSettings?
  ) throws -> OfflineStart {
    let version = lease.mediaVersionId
    guard allowed, !connected, var copy = books[version], !busy.contains(version), copy.valid,
      copy.book.id == lease.itemId, timeline == copy.manifest.timeline, timeline.contains(point),
      copy.includes(timeline.track(at: point.bookMs)),
      lease.deviceId == api.identity.deviceId, lease.syncDeadlineAt > Date()
    else { throw ReaderError.unavailable }
    let previous = copy.sync
    // The stream and download have the very same timeline and event sequence.
    // Preserve its current base revision, including any in-flight batch.
    try progress.retainForOffline(lease)
    copy.sync = lease
    copy.skip = skip
    try store(copy)
    if previous?.branchId != lease.branchId { try progress.retireOffline(previous) }
    return OfflineStart(
      version: version,
      book: copy.book,
      position: point,
      sync: lease,
      skip: skip,
      expires: copy.expires
    )
  }
}

extension Downloads {
  func localBooks(matching query: String, library: ReaderID?) -> [OfflineBook] {
    guard allowed else { return [] }
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return ordered.filter { copy in
      guard copy.valid, library == nil || copy.book.libraryId == library else { return false }
      let book = copy.book
      return term.isEmpty || [book.title, book.author, book.narrator].contains { $0.localizedStandardContains(term) }
    }
  }
}

/// Decode large timelines, manifests and saved positions once, before
/// installing a reader. Only the matching device directory can consume it.
struct DownloadInventory: Sendable {
  static let queueFile = "transfer-queue.json"
  let playback: Result<SavedPlaybackQueue?, ReaderError>
  let owner: String
  let folder: URL
  private(set) var books: [ReaderID: OfflineBook] = [:]
  private(set) var positions: [ReaderID: LocalResume] = [:]
  private(set) var damaged = false
  private(set) var waitingForStartup: [ReaderID] = []

  static func load(for identity: ReaderIdentity) async throws -> Self {
    try Self(files: DeviceFiles(identity: identity), identity: identity)
  }

  init(files: DeviceFiles, identity: ReaderIdentity) throws {
    owner = identity.deviceKey
    folder = files.folder
    do { playback = .success(try SavedPlaybackQueue.read(from: files)) } catch { playback = .failure(.storage) }
    for name in try files.names(ending: OfflineBook.suffix) {
      do {
        guard var saved: OfflineBook = try files.load(name), saved.file == name else { throw ReaderError.storage }
        try saved.validate(device: identity.deviceId)
        if saved.transferId != nil && saved.status == .incomplete {
          do {
            if let cursor: DownloadCheckpoint = try files.load(saved.checkpointFile) { try saved.restore(cursor) }
          } catch { damaged = true }
        }
        books[saved.id] = saved
        if let point: LocalResume = try files.load(saved.resumeFile), saved.manifest.timeline.contains(point.position) {
          positions[saved.id] = point
        }
      } catch { damaged = true }
    }
    do {
      let saved: [ReaderID] = try files.load(Self.queueFile) ?? []
      var seen = Set<ReaderID>()
      waitingForStartup = saved.filter { id in
        guard let status = books[id]?.status else { return false }
        return (status == .incomplete || status == .damaged) && seen.insert(id).inserted
      }
    } catch { damaged = true }
  }
}
