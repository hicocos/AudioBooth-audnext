import Foundation
import Observation

@MainActor @Observable
final class ReaderPlayer {
  let api: ReaderAPI
  let sessions: PlaybackSessions
  let progress: ProgressQueue
  let hearts: PlaybackFavorites
  var supportsFavorites = false { didSet { if oldValue != supportsFavorites { publish() } } }
  var returnPoint: SeekReturn?
  @ObservationIgnored var returnTimeout: Task<Void, Never>?
  var sequenceID = ReaderID() { didSet { if sequenceID != oldValue { clearReturnPoint() } } }
  var preceding: [PlayRequest] = []
  var sequenceOffset: Int { preceding.count }
  var favoriteSource: FavoriteSource?
  @ObservationIgnored var favoriteJob: Task<Void, Never>?
  @ObservationIgnored var favoriteRequest = ReaderID()
  @ObservationIgnored var favoriteRetry: FavoriteStep?
  var checkingFavorites = false
  var favoriteIssue: String?
  var moreFavorites: Bool { favoriteSource?.hasMore == true }
  var hasFollowing: Bool { !queue.isEmpty || moreFavorites }
  var hasSequence: Bool { !preceding.isEmpty || hasFollowing }
  var selectionCount: String { "\(sequenceOffset + 1 + queue.count)" + (moreFavorites ? "+" : "") }
  var journal: ListeningJournal?
  var settings: ReaderSettings?
  @ObservationIgnored var addSystemBookmark: (@MainActor () -> Void)?

  var systemBookmarkTarget: SystemBookmarkTarget? {
    guard settings?.systemBookmarks == true, !privateLockScreen, hasSession, addSystemBookmark != nil,
      let scope = seekScope, let track, let book, book.id == current?.itemId, book.mediaVersionId == scope.version,
      resumeChoice == nil, displayedMs < range.upperBound
    else { return nil }
    return SystemBookmarkTarget(scope: scope, track: track.id)
  }
  var bedtime: BedtimeRecord?
  @ObservationIgnored var sleepOrigin: BedtimeRecord.Start? {
    didSet { if oldValue != sleepOrigin { bedtimeHeard = [] } }
  }
  @ObservationIgnored var bedtimeHeard: [Range<Int64>] = []
  @ObservationIgnored var sleepDeadline: ContinuousClock.Instant?
  @ObservationIgnored var lastGain: Float = 1
  let output: any AudioOutput
  let downloads: Downloads?
  var offline: OfflineStart?
  var syncLease: PlaybackLease? { activeLease ?? offline?.sync }
  var hasSession: Bool { activeLease != nil || offline != nil }

  // Keep the dismissal token and preview through a failure or slot release.
  // The loading UI ends on failure, but the previous list remains playable.
  var pendingPlayback: PlaybackPreparation?
  var awaitingFirstPlayback: Bool { pendingPlayback != nil }
  var preparation: PlaybackPreparation? {
    if case .failed = state { return nil }
    return pendingPlayback
  }
  @ObservationIgnored var initialSeekPending = false
  var book: BookDetail?
  var current: PlayRequest? {
    didSet {
      if current?.id != oldValue?.id { clearReturnPoint() }
      updateClock(force: true)
    }
  }
  var queue: [PlayRequest] = [] {
    didSet { saveQueue() }
  }
  var savedQueue: SavedPlaybackQueue?
  @ObservationIgnored var queueFiles: DeviceFiles?
  @ObservationIgnored var growingSelection: ReaderID?
  @ObservationIgnored var playingChanged: (@MainActor () -> Void)?
  var state: PlayerState = .idle {
    didSet {
      if state != .playing && oldValue == .playing { updateClock(force: true) }
      if (state == .playing) != (oldValue == .playing) { playingChanged?() }
    }
  }
  var resumeChoice: OfflineResumeChoice?
  /// The scrubber, caption tracking and saved positions use the precise
  /// media clock. Labels and directory rows observe slower, independent
  /// values so a time callback does not rebuild the entire navigation tree.
  var positionMs: Int64 = 0 {
    didSet { updateClock(force: state != .playing || positionMs < oldValue) }
  }
  private(set) var clockMs: Int64 = 0
  private(set) var chapter: Chapter?
  private(set) var track: Track?
  private(set) var nextPosition: Int64?
  var processing: ProcessingState = .inactive
  var speed: Double = 1
  var preference: PlaybackPreference = .automatic
  private(set) var sessionPreference: PlaybackPreference = .automatic
  var skipStore: SkipStore?
  var skip: SkipSettings?
  @ObservationIgnored private(set) var sleepRevision = ReaderID()
  var sleep: SleepPlan? {
    didSet {
      if oldValue != sleep {
        sleepRevision = ReaderID()
        updatePlaybackBoundary()
        updateSleepGain()
      }
    }
  }
  var loop: ListeningLoop? { didSet { if oldValue != loop { updatePlaybackBoundary() } } }
  var finishChapter = false { didSet { updateSleepGain() } }
  var resumeAtChapter = false { didSet { if resumeAtChapter != oldValue { updateClock(force: true) } } }
  var wantsPlayback = false
  var waitingForConnection = false
  var networkAvailable = true { didSet { if networkAvailable != oldValue { publish() } } }
  var preferDownloaded = false
  var switchOnDisconnect = true
  var notice: String?
  var mode: Playback.Mode?
  var timeline: Timeline? { didSet { updateClock(force: true) } }
  var activeLease: PlaybackLease?
  var interruptionResume = false
  var privateLockScreen = false { didSet { publish() } }
  var backStep: Int64 { settings?.backStep ?? seekStep }
  var seekStep: Int64 = 15_000 { didSet { if oldValue != seekStep { publish() } } }

  @ObservationIgnored var operation: Task<Void, Never>?
  @ObservationIgnored var renewal: Task<Void, Never>?
  @ObservationIgnored var releaseTimer: Task<Void, Never>?
  @ObservationIgnored var sleepTask: Task<Void, Never>?
  @ObservationIgnored var stallTask: Task<Void, Never>?
  @ObservationIgnored var stallDeadline: ContinuousClock.Instant?
  @ObservationIgnored var watchedOutput: ReaderID?
  @ObservationIgnored var authorizationTimer: Task<Void, Never>?
  @ObservationIgnored var playback: Playback?
  @ObservationIgnored var outputId: ReaderID?
  @ObservationIgnored var slice: (any AudioWindow)?
  @ObservationIgnored var access: MediaAccess?
  @ObservationIgnored var staged: StagedTrack?
  @ObservationIgnored var prefetch: Task<Void, Never>?
  @ObservationIgnored var advancedTarget = false
  @ObservationIgnored var triedStaging = false
  @ObservationIgnored var meter: ListeningMeter?
  @ObservationIgnored var recoveryCount = 0
  @ObservationIgnored var stableAfter: Int64?
  @ObservationIgnored var reopenedLease = false
  @ObservationIgnored var forcedTrack: ReaderID?
  @ObservationIgnored var playEventNeeded = false
  @ObservationIgnored var hasRecorded = false
  var opening = false
  var pausedSeek: Position?
  @ObservationIgnored var releasedRevision: Int64?
  @ObservationIgnored var pausedRefresh = ReaderID()
  @ObservationIgnored var completionProbe: Task<Void, Never>?
  @ObservationIgnored var completionRevision: Int64?
  @ObservationIgnored var pausedSince: ContinuousClock.Instant?
  @ObservationIgnored var lastNowPlayingSecond: Int64 = -1
  @ObservationIgnored var generation = ReaderID()

  init(
    api: ReaderAPI,
    sessions: PlaybackSessions,
    progress: ProgressQueue,
    output: any AudioOutput,
    downloads: Downloads? = nil
  ) {
    self.api = api
    self.sessions = sessions
    self.progress = progress
    self.hearts = PlaybackFavorites(api: api)
    self.output = output
    self.downloads = downloads
    downloads?.availabilityChanged = { [weak self] version, ordinal in
      self?.refreshDownloadedQueue(version, added: ordinal)
    }
    hearts.changed = { [weak self] message in
      if let message { self?.notice = message }
      self?.publish()
    }
    output.event = { [weak self] id, event in self?.receive(event, id: id) }
    output.control = { [weak self] command in self?.handle(command) }
    progress.resolved = { [weak self] lease, result in
      guard let self, result.branchMode == .historyOnly else { return }
      // A second device can resolve the conflict while this player is
      // running. Seal the old interval before adopting the chosen cursor.
      if syncLease?.branchId == lease.branchId {
        endPlayback(keepList: true)
        notice = "续听位置已更新。再次播放将使用确认后的进度。"
      }
      do {
        try self.downloads?.adoptResolution(result, for: lease)
      } catch { notice = ReaderError.message(error) }
    }
  }

  // At a sleep boundary the sync cursor points at the next millisecond.
  // Keep the completed episode visible until the reader resumes.
  var displayedMs: Int64 {
    if resumeAtChapter || (current?.selection != nil && positionMs == range.upperBound) {
      return max(range.lowerBound, positionMs - 1)
    }
    return positionMs
  }
  var durationMs: Int64 { timeline?.durationMs ?? 0 }
  var range: ClosedRange<Int64> {
    if let timeline, let selection = current?.selection, let track = try? selection.checked(in: timeline) {
      return track.offsetMs...track.endMs
    }
    return 0...durationMs
  }

  var canNext: Bool { (!awaitingPosition && nextPosition != nil) || hasFollowing }
  var canPrevious: Bool { (!awaitingPosition && timeline != nil) || !preceding.isEmpty }

  private func updateClock(force: Bool) {
    let time = displayedMs
    let section = timeline?.chapter(at: time)
    let audio = timeline?.track(at: time)
    let next = current?.selection == nil ? timeline?.next(after: time) : nil
    if force || positionMs / 1_000 != clockMs / 1_000 || section?.id != chapter?.id || audio?.id != track?.id {
      if clockMs != positionMs { clockMs = positionMs }
    }
    if section != chapter { chapter = section }
    if audio != track { track = audio }
    if next != nextPosition { nextPosition = next }
  }

  func handle(_ command: SystemControl) {
    switch command {
    case .play: resume()
    case .pause, .unplug: pause()
    case .toggle: toggle()
    case .stop: stop()
    case .previous:
      if settings?.remoteSkips == true { userSeek(positionMs - backStep) } else { previous() }
    case .next:
      if settings?.remoteSkips == true { userSeek(positionMs + seekStep) } else { next() }
    case .favorite(let value, let target): hearts.set(value, for: target)
    case .bookmark(let target):
      guard systemBookmarkTarget == target else { return }
      addSystemBookmark?()
    case .move(let delta): userSeek(positionMs + max(-durationMs, min(delta, durationMs)))
    case .seek(let ms): userSeek(range.lowerBound + min(max(0, ms), range.upperBound - range.lowerBound))
    case .rate(let speed): setSpeed(speed)
    case .audioUnavailable:
      pause()
      notice = "暂时无法启用系统音频，请稍后点播放重试。"
    case .mediaServicesReset:
      guard current != nil else { return }
      // A system media reset requires a new user action before playback.
      pause()
      clearOutput()
      state = .paused
      publish()
      notice = "系统音频已重置，点播放可从原位置继续。"
    case .interrupt:
      // iOS may report the same interruption more than once. An explicit
      // pause or disconnect still clears this flag, including while paused.
      let active = wantsPlayback || interruptionResume
      pause()
      interruptionResume = active
    case .interruptionEnded(let shouldResume):
      if shouldResume && interruptionResume { resume() }
      interruptionResume = false
    }
  }

  /// Serialize replacements. A cancelled operation still owns its original
  /// close instruction, even when several taps arrive before its first await.
  func replace(releasing lease: PlaybackLease? = nil, _ work: @escaping @MainActor (ReaderPlayer) async throws -> Void)
  {
    let previous = operation
    previous?.cancel()
    let token = ReaderID()
    generation = token
    operation = Task { [weak self] in
      await previous?.value
      guard let self else { return }
      if let lease {
        do { try await sessions.close(lease.sessionId) } catch { notice = "旧播放会话将在重新连接后关闭。" }
      }
      guard token == generation, !Task.isCancelled else { return }
      defer { if token == generation { operation = nil } }
      do { try await work(self) } catch {
        guard token == generation, !Task.isCancelled else { return }
        fail(error)
      }
    }
  }

  func play(
    _ entry: PlayRequest,
    then following: [PlayRequest]? = nil,
    precededBy earlier: [PlayRequest] = [],
    decision: OfflineResumeChoice.Decision? = nil,
    continuingDownload: ReaderID? = nil,
    preview: AlbumPreview? = nil,
    favorites: FavoriteSource? = nil,
    continuingTimer: Bool = false
  ) {
    // Resolve the implicit cursor only after checking the site's progress.
    // A direct tap on the same local selection must not reload a stale
    // checkpoint, cancel a timer or replace an edited queue.
    let expand = entry.selection == nil && entry.download != nil && (following == nil || decision != nil)
    if expand, entry.position == nil, let version = entry.download, current?.download == version,
      current?.itemId == entry.itemId, current?.selection != nil, offline?.version == version,
      downloads?.books[version]?.selection != nil || growingSelection == sequenceID
    {
      resume()
      return
    }
    // Reopening the current book can resume its list. Choosing a new list
    // (even one with a single item) or an individual episode replaces it.
    let sameEntry =
      current?.id == entry.id && current?.selection == entry.selection
      && current?.download == entry.download && (entry.stream == nil || entry.stream == current?.stream)
    let keepList = sameEntry && entry.selection == nil && following == nil
    if sameEntry, entry.position == nil, hasSession, book != nil, favorites?.initial == nil {
      if !keepList {
        loop = nil
        replaceFollowing(following ?? [], after: entry, precededBy: earlier, favorites: favorites)
        if positionMs >= range.upperBound { seek(chapterStart(range.lowerBound)) }
        if case .episodes(let count) = sleep { setSleep(chapters: count) }
        publish()
      }
      resume()
      return
    }
    let pending = pendingPlayback
    let hint =
      preview ?? favorites?.preview(for: entry)
      ?? (book?.id == entry.itemId ? book.map { AlbumPreview($0, at: displayedMs) } : nil)
      ?? pending?.preview
    let old = retire()
    pendingPlayback = PlaybackPreparation(entry, card: hint)
    resumeAtChapter = false
    resumeChoice = nil
    pausedSeek = nil
    releasedRevision = nil
    pausedSince = nil
    current = entry
    if let settings { speed = settings.customSpeed(for: entry.itemId) ?? settings.speed }
    sessionPreference = entry.stream ?? preference
    book = nil
    positionMs = 0
    timeline = nil
    skip = nil
    state = .loading
    wantsPlayback = true
    notice = nil
    if !keepList {
      let growing =
        continuingDownload != nil && continuingDownload == entry.download
        && continuingDownload == entry.selection?.version
      replaceFollowing(following ?? [], after: entry, precededBy: earlier, growing: growing, favorites: favorites)
    }
    recoveryCount = 0
    stableAfter = nil
    reopenedLease = false
    forcedTrack = nil
    interruptionResume = false
    // A new selection cancels chapter timers and their bedtime marker.
    // Reopening the same playback or continuing a timed list keeps both.
    if !continuingTimer {
      switch sleep {
      case .chapter, .episodes: cancelSleep()
      default: break
      }
    }
    opening = true
    waitingForConnection = false
    replace(releasing: old) { player in
      let operation = player.generation
      defer { if player.generation == operation { player.opening = false } }
      if let favorites, try await player.verifyInitialFavorite(entry, source: favorites) == false { return }
      try await player.open(entry, decision: decision, expand: expand)
    }
  }

  func reopen(_ entry: PlayRequest) {
    play(
      entry,
      then: queue,
      precededBy: preceding,
      continuingDownload: growingSelection == sequenceID ? entry.download : nil,
      favorites: favoriteSource,
      continuingTimer: true
    )
  }

  private func open(_ entry: PlayRequest, decision: OfflineResumeChoice.Decision?, expand: Bool) async throws {
    if let version = entry.download {
      try await openDownloaded(version, entry: entry, decision: decision, expand: expand)
      return
    }
    if let copy = downloadForOpening(entry) {
      try await openDownloaded(copy.id, entry: entry)
      return
    }
    async let settings = fetchSkip(entry.itemId)
    let detail = try await api.book(entry.itemId)
    try Task.checkCancellation()
    downloads?.observePermissions(detail)
    let layout = try detail.checkedTimeline()
    let requested = try entry.start(in: layout)
    try Task.checkCancellation()
    if entry.stream == nil, preferDownloaded, detail.permissions.download,
      downloads?.books[layout.mediaVersionId]?.valid == true,
      downloads?.books[layout.mediaVersionId]?.covers(entry) == true,
      downloads?.allowed == true
    {
      try await openDownloaded(layout.mediaVersionId, entry: entry)
      return
    }
    book = detail
    timeline = layout
    positionMs = requested ?? range.lowerBound
    watchCompletion(entry.itemId)

    // With a single slot, the release has completed before reaching here.
    // Give a previous branch of this same book a chance to save its position.
    for branch in progress.pendingBranches where branch.lease.itemId == entry.itemId && branch.conflict == nil {
      await progress.flush(branch.id)
    }
    try Task.checkCancellation()
    let command = CreatePlayback(
      device: api.identity.deviceId,
      item: detail.id,
      timeline: layout,
      startMs: requested,
      mode: sessionPreference
    )
    let initial = try await sessions.create(command)
    if Task.isCancelled {
      try? await sessions.close(initial.session.sessionId)
      return
    }
    activeLease = initial.session
    timeline = initial.timeline
    positionMs = initial.position.bookMs
    playEventNeeded = true
    scheduleRenewal(initial.session)
    let fetched = await settings
    try Task.checkCancellation()
    skip = fetched
    var start = positionMs
    if start >= range.upperBound { start = range.lowerBound }
    start = initialPosition(start, for: entry)
    if start != positionMs {
      positionMs = start
      record(.seek)
      if initial.state == .ready, try initial.slice(at: start) != nil {
        try await prepare(initial, at: start)
      } else {
        try await select(at: start)
      }
    } else {
      try await prepare(initial, at: start)
    }
  }

  private func fetchSkip(_ item: ReaderID) async -> SkipSettings? {
    if let skipStore { return await skipStore.read(item, online: networkAvailable) }
    return try? await api.skipSettings(item: item)
  }

  func clearOutput() {
    processing = .inactive
    prefetch?.cancel()
    prefetch = nil
    // A speculative selection may have reached the server before cancellation.
    // Never present its old target as current after a seek or a sleep boundary.
    if advancedTarget { playback = nil }
    advancedTarget = false
    outputId = nil
    stopWatchingStall()
    authorizationTimer?.cancel()
    output.clear()
    access = nil
    staged = nil
    triedStaging = false
    slice = nil
    meter = nil
  }

  /// Seal the listening interval before handing the lease back. The close
  /// request can now finish in the background without touching a new player.
  private func retire() -> PlaybackLease? {
    cancelFavoriteCheck()
    initialSeekPending = false
    clearReturnPoint()
    settle()
    let old = activeLease
    if hasSession && hasRecorded {
      record(.stop)
      if let lease = syncLease { progress.schedule(lease.branchId) }
    }
    completionProbe?.cancel()
    completionProbe = nil
    completionRevision = nil
    hasRecorded = false
    waitingForConnection = false
    opening = false
    offline = nil
    activeLease = nil
    releaseTimer?.cancel()
    renewal?.cancel()
    playback = nil
    mode = nil
    clearOutput()
    loop = nil
    hearts.reset()
    output.update(nil)
    return old
  }

  /// A late tap on the close button must not stop a different book or a
  /// session which has already started playing.
  @discardableResult
  func cancelPreparation(_ id: ReaderID) -> Bool {
    guard let pending = pendingPlayback, pending.id == id else { return false }
    endPlayback(keepList: true)
    notice = nil
    return true
  }

  func stop() {
    endPlayback(keepList: awaitingFirstPlayback)
  }

  private func endPlayback(keepList: Bool) {
    let old = retire()
    cancelSleep()
    wantsPlayback = false
    interruptionResume = false
    current = nil
    pendingPlayback = nil
    growingSelection = nil
    pausedSince = nil
    resumeAtChapter = false
    resumeChoice = nil
    pausedSeek = nil
    book = nil
    timeline = nil
    positionMs = 0
    preceding = []
    favoriteSource = nil
    queue = []
    if !keepList { forgetQueue() }
    state = .idle
    output.stop()
    replace(releasing: old) { _ in }
  }

  func shutDown() async {
    let branch = syncLease?.branchId
    // Closing a reader (including switching accounts) must not remove
    // this device's saved selection. Stopping a started book still clears it.
    endPlayback(keepList: true)
    await operation?.value
    if let branch { await progress.flush(branch) }
    progress.cancel()
  }

  func fail(_ error: Error) {
    // Only skip a permanently stale selection. Authentication, quotas,
    // decoding and connectivity failures require their own recovery paths.
    if let failure = error as? ReaderError, current?.selection != nil, activeLease == nil, offline == nil,
      wantsPlayback, hasFollowing, failure.invalidatesEntry, favoriteSource?.explicit != current?.id
    {
      advanceQueue(skippingInvalid: true)
      notice = favoriteSource == nil ? "音频已失效，已跳到下一项。" : "音频已失效，正在核对后续收藏。"
      return
    }
    if let failure = error as? ReaderError, ["SESSION_CLOSED", "SESSION_SUSPENDED"].contains(failure.code ?? ""),
      !reopenedLease, wantsPlayback, networkAvailable, hasRecorded, activeLease != nil,
      let current, let timeline, positionMs < range.upperBound
    {
      // A server can retire a suspended lease while iOS has frozen the app.
      // Seal and close that branch before opening exactly one replacement.
      settle()
      let point = timeline.position(at: min(positionMs, range.upperBound - 1))
      reopen(current.resuming(point))
      reopenedLease = true
      stableAfter = point.bookMs + 5000
      notice = "原播放会话已结束，正在从断点恢复。"
      return
    }
    if (error as? ReaderError) == .network, !networkAvailable, current?.download == nil,
      wantsPlayback || state == .paused
    {
      waitForNetwork()
      return
    }
    // Before a session exists, the displayed zero is a placeholder. Retrying
    // that request must still ask the site for the reader's saved position.
    if hasSession, let timeline, positionMs < range.upperBound {
      settle()
      pausedSeek = timeline.position(at: min(positionMs, range.upperBound - 1))
    }
    if !hasSession, let source = favoriteSource, source.explicit == current?.id {
      favoriteSource?.initial = .picked
      favoriteSource?.approved = nil
    }
    let old = retire()
    state = .failed(ReaderError.message(error))
    wantsPlayback = false
    output.stop()
    replace(releasing: old) { _ in }
  }

  func toggle() {
    if wantsPlayback { pause() } else { resume() }
  }

  func pause() {
    interruptionResume = false
    if checkingFavorites { cancelFavoriteCheck() }
    guard wantsPlayback else { return }
    pausedSince = hasRecorded && !resumeAtChapter && !waitingForConnection && outputId != nil ? .now : nil
    wantsPlayback = false
    output.pause()
    settle()
    state = .paused
    stopWatchingStall()
    if hasSession && hasRecorded {
      record(.pause)
      if let lease = syncLease { progress.schedule(lease.branchId) }
    }
    publish()
    releaseTimer?.cancel()
    releaseTimer = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(120)) } catch { return }
      self?.releasePausedSession()
    }
  }

  func releasePausedSession() {
    guard !wantsPlayback, let lease = activeLease else { return }
    releasedRevision = progress.branches[lease.branchId]?.base ?? lease.initialBaseRevision
    if resumeAtChapter || (!hasRecorded && current?.position != nil), positionMs < range.upperBound {
      pausedSeek = timeline?.position(at: positionMs)
    }
    let old = retire()
    output.stop()
    replace(releasing: old) { _ in }
  }

  func resume() {
    guard let current, !wantsPlayback, resumeChoice == nil else { return }
    releaseTimer?.cancel()
    interruptionResume = false
    let shouldRewind = pausedSince.map { $0.duration(to: .now) >= .seconds(30) } ?? false
    pausedSince = nil
    if waitingForConnection {
      wantsPlayback = true
      state = .buffering
      if networkAvailable { reconnect() } else if !hasSession { _ = switchToLocalCopy() }
      return
    }
    guard hasSession || opening else {
      if let pausedSeek {
        reopen(current.resuming(pausedSeek))
      } else if case .failed = state {
        reopen(current)
      } else if timeline != nil, positionMs >= range.upperBound, hasFollowing {
        wantsPlayback = true
        advanceQueue()
      } else if current.selection != nil, let timeline, positionMs < range.upperBound {
        let start = shouldRewind ? rewindStart(positionMs) : positionMs
        reopen(current.resuming(timeline.position(at: start)))
      } else {
        reopen(current.inSequence)
      }
      return
    }
    guard localPlaybackAuthorized() else { return }
    pausedSeek = nil
    wantsPlayback = true
    playEventNeeded = true
    let boundary = resumeAtChapter
    resumeAtChapter = false
    if positionMs >= range.upperBound, timeline != nil {
      if hasFollowing { advanceQueue() } else { seek(chapterStart(range.lowerBound)) }
    } else if boundary {
      transition(to: positionMs)
    } else if shouldRewind && rewindStart(positionMs) < positionMs {
      seek(rewindStart(positionMs))
    } else if let slice, positionMs >= slice.endMs {
      transition(to: positionMs)
    } else if let lease = activeLease, lease.activeUntil <= Date() {
      guard networkAvailable else { waitForNetwork(); return }
      let target = positionMs
      clearOutput()
      state = .loading
      replace { player in try await player.select(at: target) }
    } else if outputId != nil {
      if let access, access.expiresAt.timeIntervalSinceNow < 30 {
        reloadCredentials()
        return
      }
      do {
        state = .buffering
        try output.play(rate: speed)
        watchStall()
      } catch { fail(error) }
    } else {
      state = .loading
      if hasSession && operation == nil {
        let ms = positionMs
        replace { player in try await player.select(at: ms) }
      }
    }
  }

  /// Switch only this album. The next album follows the saved preference.
  /// Retire the current session before creating the replacement, even on a
  /// server with a single playback slot.
  func changeSource(to stream: PlaybackPreference?) {
    guard let current, let timeline, !opening, resumeChoice == nil else { return }
    let version = timeline.mediaVersionId
    if stream == nil {
      guard let downloads, downloads.allowed, let copy = downloads.books[version],
        copy.book.id == current.itemId, copy.valid
      else { notice = ReaderError.downloadDenied.errorDescription; return }
      guard copy.covers(current) else { notice = ReaderError.missingTrack.errorDescription; return }
    } else if !networkAvailable {
      notice = ReaderError.network.errorDescription
      return
    }
    settle()
    let point = timeline.position(at: min(range.upperBound - 1, max(range.lowerBound, positionMs)))
    let playing = wantsPlayback
    func updated(_ entry: PlayRequest) -> PlayRequest {
      if let stream { return entry.streaming(stream) }
      // Never stamp an undownloaded neighbor as a local file. In a mixed
      // list it should keep its original source and position in the queue.
      guard downloads?.books[version]?.covers(entry) == true else { return entry }
      return entry.onDevice(version)
    }
    let target = updated(current.resuming(point))
    var continuation = queue
    for i in continuation.indices {
      guard continuation[i].itemId == current.itemId && continuation[i].selection?.version == version else { break }
      continuation[i] = updated(continuation[i])
    }
    var previous = preceding
    for i in previous.indices.reversed() {
      guard previous[i].itemId == current.itemId && previous[i].selection?.version == version else { break }
      previous[i] = updated(previous[i])
    }
    play(target, then: continuation, precededBy: previous, favorites: favoriteSource, continuingTimer: true)
    if !playing { pause() }
  }

  /// Explicit timestamps (bookmarks, manual seeks, selected tracks and
  /// recovery) are exact. Only an ordinary resume can rewind for context.
  func initialPosition(_ ms: Int64, for request: PlayRequest) -> Int64 {
    if request.startsChapter {
      let first = chapterStart(ms)
      if first != ms { return first }
    }
    guard request.position == nil && request.selection == nil else { return ms }
    return rewindStart(ms)
  }

  private func rewindStart(_ ms: Int64) -> Int64 {
    guard let timeline, let seconds = settings?.rewindSeconds, seconds > 0, loop == nil else { return ms }
    let start = max(range.lowerBound, timeline.chapter(at: ms)?.startMs ?? 0)
    let audible = chapterStart(start)
    let lower = ms >= audible ? audible : start
    return max(lower, ms - Int64(min(seconds, 30)) * 1_000)
  }

  func useAlbumSpeed(_ enabled: Bool) {
    guard let item = current?.itemId, let settings else { return }
    settings.setCustomSpeed(enabled ? speed : nil, for: item)
    if !enabled { setSpeed(settings.speed) }
  }

  func setSpeed(_ rate: Double, defaultOnly: Bool = false) {
    guard (0.5...3).contains(rate) else { return }
    if let settings {
      if let item = current?.itemId, settings.customSpeed(for: item) != nil {
        if defaultOnly { settings.speed = rate; return }
        settings.setCustomSpeed(rate, for: item)
      } else {
        settings.speed = rate
      }
    }
    guard rate != speed else { return }
    settle()
    speed = rate
    if state == .playing { meter = ListeningMeter(at: positionMs, speed: rate) }
    // AVPlayer may already be waiting for data with the previous defaultRate.
    // Apply the new rate there too, without waking a paused or detached output.
    if wantsPlayback, outputId != nil, state == .playing || state == .buffering {
      do { try output.play(rate: rate) } catch { fail(error) }
    }
    publish()
  }

  /// Applies only at an actual boundary. Never adjust an explicit seek.
  func chapterStart(_ time: Int64) -> Int64 {
    guard let timeline, let skip, skip.itemId == current?.itemId,
      timeline.chapter(at: time)?.startMs == time
    else { return time }
    let target = skip.start(in: timeline, at: time)
    return target < range.upperBound ? target : time
  }

  func previous() {
    guard canPrevious else { return }
    if favoriteSource != nil, !preceding.isEmpty {
      followFavorites(.previous)
      return
    }
    guard !awaitingPosition, let timeline else {
      // There is no chapter clock when the next book is unavailable.
      // The previous entry is still playable and retains the pause intent.
      if let entry = preceding.last { selectEntry(entry.id) }
      return
    }
    if current?.selection != nil {
      if let entry = preceding.last { selectEntry(entry.id) } else { seek(chapterStart(range.lowerBound)) }
    } else {
      userSeek(chapterStart(timeline.previous(before: displayedMs)))
    }
  }

  func next() {
    guard canNext else { return }
    if !awaitingPosition, let nextPosition { userSeek(chapterStart(nextPosition)) } else { advanceQueue() }
  }

  /// Adjacent selections of one edition share the same validated timeline,
  /// slot and sync sequence. A different edition always opens a new session.
  var nextEpisode: Track? { favoriteSource == nil ? queue.first.flatMap(compatibleEpisode) : nil }

  private func compatibleEpisode(_ next: PlayRequest) -> Track? {
    guard let current, current.selection != nil,
      current.itemId == next.itemId, next.position == nil, let selection = next.selection,
      next.download == nil || next.download == current.download,
      next.stream == nil || (offline == nil && next.stream == sessionPreference),
      let timeline, hasSession, !opening
    else { return nil }
    if let offline, downloads?.books[offline.version]?.covers(next) != true { return nil }
    return try? selection.checked(in: timeline)
  }

  func advanceQueue(skippingInvalid: Bool = false) {
    if favoriteSource != nil, hasFollowing {
      let ended = timeline != nil && positionMs >= range.upperBound
      followFavorites(.next(ended: ended, skippingInvalid: skippingInvalid))
      return
    }
    guard let current, let next = queue.first else { stop(); return }
    var earlier = preceding
    if !skippingInvalid { earlier.append(current.inSequence) }
    move(to: next, earlier: earlier, following: Array(queue.dropFirst()))
  }

  func selectEntry(_ id: CollectionMember, startPlayback: Bool = false) {
    guard let current, current.id != id else { return }
    if favoriteSource != nil {
      followFavorites(.select(id, start: startPlayback, point: nil, chapter: false))
      return
    }
    let all = preceding + [current.inSequence] + queue
    guard let index = all.firstIndex(where: { $0.id == id }) else { return }
    move(to: all[index], earlier: Array(all.prefix(index)), following: Array(all.dropFirst(index + 1)))
    if startPlayback && !wantsPlayback { resume() }
  }

  /// A note, history result or chapter can point at a different episode
  /// that is already in this sequence. Keep the slot and exact timestamp
  /// only when it belongs to the same validated edition and source.
  func jumpToQueuedEpisode(_ entry: PlayRequest) -> Bool {
    guard let current, let selection = current.selection, entry.itemId == current.itemId,
      let timeline, let point = entry.position, point.trackId != selection.track.id,
      point.bookMs < timeline.durationMs, timeline.contains(point), resumeChoice == nil,
      entry.download == nil || entry.download == current.download,
      entry.stream == nil || (offline == nil && entry.stream == sessionPreference)
    else { return false }
    let member = CollectionMember(entry.itemId, track: point.trackId)
    let entries = preceding + [current.inSequence] + queue
    guard let index = entries.firstIndex(where: { $0.id == member }),
      entry.selection == nil || entry.selection == entries[index].selection,
      let episode = compatibleEpisode(entries[index]),
      (episode.offsetMs..<episode.endMs).contains(point.bookMs)
    else { return false }
    if let offline {
      guard let downloads, downloads.allowed, downloads.books[offline.version]?.valid == true else { return false }
    }
    if favoriteSource != nil {
      followFavorites(.select(member, start: true, point: point, chapter: entry.startsChapter))
      return true
    }
    move(
      to: entries[index],
      earlier: Array(entries.prefix(index)),
      following: Array(entries.dropFirst(index + 1)),
      requested: point,
      fromDirectory: entry.startsChapter
    )
    if !wantsPlayback { resume() }
    return true
  }

  func move(
    to next: PlayRequest,
    earlier: [PlayRequest],
    following: [PlayRequest],
    requested: Position? = nil,
    fromDirectory: Bool = false
  ) {
    loop = nil
    defer { clampQueueTimer() }
    let playing = wantsPlayback
    guard let episode = compatibleEpisode(next), let timeline else {
      // A list originally saved online can be explicitly resumed from a
      // download. Continuing it offline is independent of the preference
      // for switching a *playing stream* when the network disappears.
      // Resolve each book only as needed and leave missing entries in order.
      let destination: PlayRequest
      if !networkAvailable, current?.download != nil, next.download == nil, next.stream == nil,
        let copy = downloads?.localMatch(next)
      {
        destination = next.onDevice(copy.id)
      } else {
        destination = next
      }
      let keepTimer: Bool
      if case .episodes = sleep { keepTimer = next.selection != nil } else { keepTimer = false }
      play(destination, then: following, precededBy: earlier, favorites: favoriteSource, continuingTimer: keepTimer)
      if !playing { pause() }
      return
    }
    settle()
    resumeAtChapter = false
    if case .chapter = sleep { cancelSleep() }
    preceding = earlier
    current = offline.map { next.onDevice($0.version) } ?? next
    queue = following
    if queue.isEmpty, let version = offline?.version { refreshDownloadedQueue(version) }
    forcedTrack = nil
    recoveryCount = 0
    if let requested {
      seek(fromDirectory ? chapterStart(requested.bookMs) : requested.bookMs)
    } else if positionMs == episode.offsetMs {
      record(.seek)
      transition(to: episode.offsetMs)
    } else {
      let start = skip?.start(in: timeline, at: episode.offsetMs) ?? episode.offsetMs
      seek(start < episode.endMs ? start : episode.offsetMs)
    }
  }

  func seek(_ ms: Int64) {
    guard let timeline, let current else { return }
    if checkingFavorites || favoriteIssue != nil { cancelFavoriteCheck() }
    pausedSince = nil
    resumeAtChapter = false
    let target = max(range.lowerBound, min(ms, range.upperBound - 1))
    if !wantsPlayback { pausedSeek = timeline.position(at: target) }
    if let loop, !(loop.start..<loop.end).contains(target) { self.loop = nil }
    if case .chapter(let end) = sleep, target >= end { cancelSleep() }
    guard hasSession else {
      if !wantsPlayback {
        // A pending reservation may still return its original cursor. Cancel
        // it before exposing the new one, and never treat a seek as Play.
        if opening {
          opening = false
          replace { _ in }
        }
        waitingForConnection = false
        positionMs = target
        saveQueue()
      } else {
        reopen(current.resuming(timeline.position(at: target)))
      }
      return
    }
    settle()
    opening = false
    waitingForConnection = false
    if repositionCurrent(at: target) { return }
    clearOutput()
    state = wantsPlayback ? .loading : .paused
    positionMs = target
    recoveryCount = 0
    record(.seek)
    publish()
    replace { player in try await player.select(at: target) }
  }
}
