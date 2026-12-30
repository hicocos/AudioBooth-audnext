import Foundation

extension ReaderPlayer {
  func localPlaybackAuthorized() -> Bool {
    guard let offline else { return true }
    do {
      guard let downloads, downloads.allowed, let copy = downloads.books[offline.version] else {
        throw ReaderError.downloadDenied
      }
      try copy.authorize()
      return true
    } catch {
      fail(error)
      return false
    }
  }

  var resumeRequiresStream: Bool {
    guard let choice = resumeChoice, let id = current?.download, let copy = downloads?.books[id],
      copy.selection != nil
    else { return false }
    return !copy.includes(copy.manifest.timeline.track(at: choice.remote.bookMs))
  }

  func chooseResume(_ choice: OfflineResumeChoice, useLocal: Bool) {
    guard resumeChoice == choice, let current, current.itemId == choice.item else { return }
    if !useLocal && resumeRequiresStream {
      guard networkAvailable else { notice = ReaderError.network.errorDescription; return }
      // Start from the site's latest confirmed cursor, even if it moved
      // while the choice was on screen.
      play(PlayRequest(current.itemId, title: current.title, stream: preference))
      return
    }
    play(
      current,
      then: queue,
      precededBy: preceding,
      decision: .init(choice: choice, useLocal: useLocal),
      favorites: favoriteSource
    )
  }

  func openDownloaded(
    _ version: ReaderID,
    entry: PlayRequest,
    decision: OfflineResumeChoice.Decision? = nil,
    expand: Bool = false
  ) async throws {
    guard let downloads, let copy = downloads.books[version], copy.book.id == entry.itemId else {
      throw ReaderError.unavailable
    }
    guard copy.covers(entry) || (expand && copy.selection != nil) else { throw ReaderError.missingTrack }
    let requested = try entry.start(in: copy.manifest.timeline).map(copy.manifest.timeline.position(at:))
    let saved: OfflineStart
    do {
      saved = try await downloads.start(version, at: requested, decision: decision)
    } catch let conflict as OfflineResumeChoice {
      try Task.checkCancellation()
      current = entry.onDevice(version)
      book = copy.book
      state = .paused
      wantsPlayback = false
      resumeChoice = conflict
      output.stop()
      return
    }
    try Task.checkCancellation()
    guard saved.book.id == current?.itemId else { throw ReaderError.mediaChanged }
    if expand, let live = downloads.books[version], live.selection != nil {
      let list = try live.selectedQueue(entry.resuming(saved.position), local: nil)
      current = list.current
      replaceFollowing(list.following, after: list.current, precededBy: list.preceding ?? [], growing: true)
    } else {
      current = entry.onDevice(version)
    }
    offline = saved
    book = saved.book
    let layout = try saved.book.checkedTimeline()
    timeline = layout
    watchCompletion(entry.itemId, cached: copy.completionRevision)
    skip = skipStore?.local(entry.itemId, fallback: saved.skip) ?? saved.skip
    positionMs = saved.position.bookMs
    if !expand, growingSelection == sequenceID {
      refreshDownloadedQueue(version)
    }
    if saved.sync == nil { notice = "离线同步尚未就绪，本次仅保存本机位置。" }
    playEventNeeded = true
    if entry.startsChapter && decision == nil {
      let start = initialPosition(positionMs, for: entry)
      if start != positionMs { positionMs = start; record(.seek) }
    }
    try await loadFile(saved, at: positionMs)
  }

  /// A direct "play downloaded" can begin while the batch is still
  /// running. Fill a gap before the next item, an empty tail or the final
  /// batch, without rebuilding a thousand-item list on every promotion.
  /// Explicit queues and user edits always own their ordering.
  func refreshDownloadedQueue(_ version: ReaderID, added: Int? = nil) {
    guard growingSelection == sequenceID, let current, current.download == version,
      offline?.version == version, let track = current.selection?.track, let downloads,
      downloads.allowed, let copy = downloads.books[version], copy.valid, copy.includes(track)
    else { return }
    if let added, let plan = copy.selection, let next = queue.first?.selection?.track,
      added <= track.ordinal || added >= next.ordinal, plan.ready.count < plan.requested.count
    {
      return
    }
    let tracks = copy.manifest.timeline.tracks
    let following = tracks.dropFirst(track.ordinal).compactMap { source -> PlayRequest? in
      if let plan = copy.selection, !plan.ready.contains(source.ordinal) { return nil }
      return PlayRequest(
        current.itemId,
        title: current.title,
        selection: TrackSelection(version: version, track: source),
        download: version
      )
    }
    guard following != queue else { return }
    let previous = returnPoint
    replaceFollowing(following, after: current, precededBy: preceding, growing: true)
    if let previous, previous.expires > .now {
      // A newly verified file only affects the tail, not the active seek.
      rememberReturn(previous.point, at: previous.changed)
    }
    publish()
  }

  func loadFile(_ saved: OfflineStart, at ms: Int64) async throws {
    guard let downloads, let timeline, offline?.version == saved.version else { throw ReaderError.unavailable }
    let track = timeline.track(at: ms)
    let url = try await downloads.file(saved.version, track: track)
    try Task.checkCancellation()
    let id = ReaderID()
    outputId = id
    slice = track
    positionMs = ms
    state = wantsPlayback ? .buffering : .paused
    try output.load(.file(url), at: ms - track.offsetMs, id: id)
    updatePlaybackBoundary()
    if wantsPlayback {
      try output.play(rate: speed)
      watchStall()
    }
    publish()
  }
}

extension ReaderPlayer {
  /// Before a session is granted there is no live cursor to carry over.
  /// Use the same exact-position and local resume checks as an explicit
  /// download. A cover from a newer edition must not select an old copy.
  func downloadForOpening(_ entry: PlayRequest) -> OfflineBook? {
    guard !networkAvailable, switchOnDisconnect, entry.download == nil, entry.stream == nil,
      !hasSession, favoriteSource?.initial == nil, let downloads, !downloads.connected,
      let copy = downloads.localMatch(entry), !downloads.busy.contains(copy.id),
      pendingPlayback?.preview.matches(copy.book) != false,
      book == nil || (book?.id == copy.book.id && book?.canPlay == true && book?.permissions.download == true),
      timeline == nil || timeline == copy.manifest.timeline
    else { return nil }
    return copy
  }

  /// Called only for an actual loss of connectivity, never for rejected
  /// credentials, certificate errors, a quota response or revoked rights.
  func switchToLocalCopy() -> Bool {
    if awaitingFirstPlayback, let current, let copy = downloadForOpening(current) {
      waitingForConnection = false
      state = .loading
      opening = true
      replace { player in
        let operation = player.generation
        defer { if player.generation == operation { player.opening = false } }
        try await player.openDownloaded(copy.id, entry: current)
      }
      return true
    }
    guard switchOnDisconnect, !networkAvailable, let downloads, let current,
      let activeLease, let timeline, positionMs < range.upperBound,
      downloads.books[timeline.mediaVersionId]?.covers(current) == true,
      let copy = try? downloads.continueLocally(
        lease: activeLease,
        point: timeline.position(at: positionMs),
        timeline: timeline,
        skip: skip
      )
    else { return false }
    self.current = current.onDevice(copy.version)
    self.activeLease = nil
    offline = copy
    waitingForConnection = false
    renewal?.cancel()
    playback = nil
    mode = nil
    state = .loading
    playEventNeeded = true
    notice = "已切换到同版本本机音频。"
    replace(releasing: activeLease) { player in
      try await player.loadFile(copy, at: copy.position.bookMs)
    }
    return true
  }
}
