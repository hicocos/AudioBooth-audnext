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

  func chooseResume(_ choice: OfflineResumeChoice, useLocal: Bool) {
    guard resumeChoice == choice, let current, current.itemId == choice.item else { return }
    play(current, then: queue, decision: .init(choice: choice, useLocal: useLocal))
  }

  func openDownloaded(
    _ version: ReaderID,
    entry: PlayRequest,
    decision: OfflineResumeChoice.Decision? = nil
  ) async throws {
    guard let downloads, let copy = downloads.books[version], copy.book.id == entry.itemId else {
      throw ReaderError.unavailable
    }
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
    current = entry.onDevice(version)
    offline = saved
    book = saved.book
    let layout = try saved.book.checkedTimeline()
    timeline = layout
    skip = saved.skip
    positionMs = saved.position.bookMs
    if saved.sync == nil { notice = "离线同步尚未就绪，本次仅保存本机位置。" }
    playEventNeeded = true
    if requested == nil, let skip, layout.chapter(at: positionMs)?.startMs == positionMs {
      let start = skip.start(in: layout, at: positionMs)
      if start != positionMs { positionMs = start; record(.seek) }
    }
    try await loadFile(saved, at: positionMs)
  }

  /// Keep an already verified local asset open while scrubbing. Each seek
  /// has a new event identity, so old EOF or seek callbacks cannot advance it.
  func repositionFile(at target: Int64) -> Bool {
    guard let offline, let track = slice as? Track, outputId != nil, operation == nil,
      target >= track.offsetMs, target < track.endMs, let downloads, downloads.allowed,
      downloads.books[offline.version]?.valid == true
    else { return false }
    let id = ReaderID()
    guard output.seekInFile(to: target - track.offsetMs, id: id) else { return false }
    outputId = id
    stallTask?.cancel()
    recoveryCount = 0
    state = wantsPlayback ? .buffering : .paused
    positionMs = target
    record(.seek)
    publish()
    if wantsPlayback {
      do {
        try output.play(rate: speed)
        watchStall()
      } catch { fail(error) }
    }
    return true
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
    if wantsPlayback {
      try output.play(rate: speed)
      watchStall()
    }
    publish()
  }
}

extension ReaderPlayer {
  /// Called only for an actual loss of connectivity, never for rejected
  /// credentials, certificate errors, a quota response or revoked rights.
  func switchToLocalCopy() -> Bool {
    guard switchOnDisconnect, !networkAvailable, let downloads, let current,
      let activeLease, let timeline, positionMs < range.upperBound,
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
