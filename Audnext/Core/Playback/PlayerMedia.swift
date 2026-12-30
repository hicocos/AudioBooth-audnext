import Foundation

extension ReaderPlayer {
  func select(at ms: Int64, transition: Bool = false) async throws {
    if let offline {
      try await loadFile(offline, at: ms)
      return
    }
    guard var lease = activeLease, let timeline else { throw ReaderError.unavailable }
    if lease.state == .suspended || lease.activeUntil <= Date() {
      lease = try await api.renew(lease)
      try Task.checkCancellation()
      activeLease = lease
      scheduleRenewal(lease)
      playback = nil
    }
    let target = timeline.position(at: ms)
    if target.trackId != forcedTrack { forcedTrack = nil }
    let selected = try await api.target(
      for: lease,
      at: target,
      ifCurrent: transition ? playback?.targetId : nil,
      forceHLS: forcedTrack != nil
    )
    try Task.checkCancellation()
    try await prepare(selected, at: ms)
  }

  func prepare(_ selected: Playback, at ms: Int64) async throws {
    let ready = try await api.ready(selected)
    try Task.checkCancellation()
    guard let lease = activeLease, ready.session.matches(lease), ready.timeline == timeline else {
      throw ReaderError.invalidResponse
    }
    guard let resource = try ready.slice(at: ms) else { throw ReaderError.unavailable }
    playback = ready
    mode = ready.mode
    try await load(resource, at: ms)
  }

  private func load(_ resource: MediaSlice, at ms: Int64, replacing old: MediaAccess? = nil) async throws {
    let permission = try await api.mediaAccess(resource, replacing: old)
    try Task.checkCancellation()
    guard let lease = activeLease, lease.mediaVersionId == resource.version, resource.includes(ms) else {
      throw ReaderError.invalidResponse
    }
    let id = ReaderID()
    outputId = id
    access = permission
    slice = resource
    positionMs = ms
    state = wantsPlayback ? .buffering : .paused
    try output.load(.stream(permission), at: resource.assetTime(ms), id: id)
    updatePlaybackBoundary()
    if wantsPlayback {
      try output.play(rate: speed)
      watchStall()
    }
    publish()
    scheduleAuthorization(permission, id: id)
  }

  /// A seek within an already authorized item needs neither a new target
  /// nor a new asset. AVFoundation must also confirm a seekable range for
  /// remote audio. Keep the same expiry and replace the event identity.
  func repositionCurrent(at target: Int64) -> Bool {
    guard let slice, outputId != nil, operation == nil, !advancedTarget,
      target >= slice.originMs, target < slice.endMs
    else { return false }
    if let offline {
      guard slice is Track, let downloads, downloads.allowed, downloads.books[offline.version]?.valid == true
      else { return false }
    } else {
      guard networkAvailable, let lease = activeLease, lease.activeUntil.timeIntervalSinceNow > 10,
        let playback, playback.session.matches(lease), let access, access.local?.valid != false,
        access.expiresAt.timeIntervalSinceNow > 30, let resource = slice as? MediaSlice,
        resource.version == lease.mediaVersionId
      else { return false }
    }
    prefetch?.cancel()
    prefetch = nil
    staged = nil
    triedStaging = false
    output.discardUpcoming()
    let id = ReaderID()
    guard output.seekInItem(to: target - slice.originMs, id: id) else { return false }
    outputId = id
    stopWatchingStall()
    if let access { scheduleAuthorization(access, id: id) }
    recoveryCount = 0
    state = wantsPlayback ? .buffering : .paused
    positionMs = target
    updatePlaybackBoundary()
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

  private func scheduleAuthorization(_ permission: MediaAccess, id: ReaderID) {
    authorizationTimer?.cancel()
    let remaining = permission.expiresAt.timeIntervalSinceNow
    authorizationTimer = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(max(1, remaining - min(20, remaining / 4)))) } catch { return }
      guard let self, outputId == id, wantsPlayback else { return }
      reloadCredentials()
    }
  }

  func reloadCredentials() {
    guard let slice = slice as? MediaSlice, let access else { return }
    guard networkAvailable else { waitForNetwork(); return }
    settle()
    let ms = positionMs
    if ms >= slice.endMs { finishSlice(); return }
    let changed = advancedTarget
    clearOutput()
    state = .buffering
    replace { player in
      if changed { try await player.select(at: ms) } else { try await player.load(slice, at: ms, replacing: access) }
    }
  }

  func scheduleRenewal(_ lease: PlaybackLease) {
    renewal?.cancel()
    renewal = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(lease.renewalDelay)) } catch { return }
      guard let self, activeLease?.sessionId == lease.sessionId else { return }
      do {
        let updated = try await api.renew(lease)
        guard !Task.isCancelled, activeLease?.sessionId == lease.sessionId else { return }
        activeLease = updated
        scheduleRenewal(updated)
        if lease.activeUntil < Date(), wantsPlayback { recover(.transport) }
      } catch {
        guard !Task.isCancelled, activeLease?.sessionId == lease.sessionId else { return }
        if (error as? ReaderError)?.canRetry == true, lease.activeUntil.timeIntervalSinceNow > 5 {
          notice = "会话续期暂未完成，正在重试。"
          try? await Task.sleep(for: .seconds(4))
          if !Task.isCancelled { scheduleRenewal(lease) }
        } else {
          fail(error)
        }
      }
    }
  }

  // Some outputs repeatedly report waiting, or remain in the playing state
  // with a frozen media clock. Only forward progress buys another interval.
  // A single sleeping task per item avoids rescheduling a timer on every tick.
  func watchStall() {
    guard wantsPlayback, let id = outputId, watchedOutput != id else { return }
    stopWatchingStall()
    watchedOutput = id
    let first = ContinuousClock.now.advanced(by: .seconds(18))
    stallDeadline = first
    stallTask = Task { [weak self] in
      var deadline = first
      while !Task.isCancelled {
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        guard !Task.isCancelled, let next = self?.checkStall(id, at: .now) else { return }
        deadline = next
      }
    }
  }

  func stopWatchingStall() {
    stallTask?.cancel()
    stallTask = nil
    watchedOutput = nil
    stallDeadline = nil
  }

  func checkStall(_ id: ReaderID, at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
    guard let deadline = stallDeadline, watchedOutput == id, outputId == id, wantsPlayback,
      state == .playing || state == .buffering
    else { return nil }
    guard now >= deadline else { return deadline }
    // An iOS wake or a busy main thread can delay periodic callbacks.
    // Inspect the engine before declaring a stall, including near EOF.
    if let slice, let media = output.mediaMs, slice.bookTime(media) > positionMs {
      receive(.time(media), id: id)
      guard outputId == id, watchedOutput == id, wantsPlayback else { return nil }
      let next = now.advanced(by: .seconds(18))
      stallDeadline = next
      return next
    }
    recover(.transport)
    return nil
  }

  func suspendLocalNetwork() {
    guard current != nil, offline == nil, !waitingForConnection, opening || hasSession else { return }
    opening = false
    replace { _ in }
    if wantsPlayback {
      waitForNetwork()
    } else {
      settle()
      clearOutput()
      state = .paused
      publish()
    }
  }

  func waitForNetwork(canChangeSource: Bool = true) {
    settle()
    clearOutput()
    if wantsPlayback && canChangeSource && switchToLocalCopy() { return }
    output.pause()
    waitingForConnection = true
    state = wantsPlayback ? .buffering : .paused
    publish()
  }

  func reconnect() {
    guard waitingForConnection, networkAvailable, wantsPlayback, let entry = current else { return }
    waitingForConnection = false
    recoveryCount = 0
    if hasSession {
      let target = min(positionMs, range.upperBound - 1)
      state = .loading
      playEventNeeded = true
      replace { player in try await player.select(at: target) }
    } else {
      play(entry, then: queue, precededBy: preceding, favorites: favoriteSource)
    }
  }

  func recover(_ failure: AudioFailure) {
    if offline != nil {
      settle()
      guard wantsPlayback else {
        // A late transport error must not turn a deliberate pause into a
        // failure, or re-activate the audio session behind the user's back.
        clearOutput()
        state = .paused
        publish()
        return
      }
      guard localPlaybackAuthorized() else { return }
      guard case .transport = failure else {
        fail(ReaderError.explanation("本机音频无法解码，请检查下载或尝试在线播放。"))
        return
      }
      if let slice, positionMs >= min(slice.endMs, range.upperBound) {
        transition(to: positionMs)
        return
      }
      guard recoveryCount == 0 else {
        fail(ReaderError.explanation("本机音频连续中断，已保留位置。请重试或检查本机音频。"))
        return
      }
      // Reopen only the already selected local track. loadFile checks the
      // current grant and file identity again, without contacting a site.
      let target = positionMs
      recoveryCount = 1
      stableAfter = target + 5_000
      clearOutput()
      state = .buffering
      publish()
      replace { player in try await player.select(at: target) }
      return
    }
    guard let lease = activeLease, let timeline else { return }
    settle()
    if !wantsPlayback {
      clearOutput()
      state = .paused
      return
    }
    if !networkAvailable {
      if case .transport = failure { waitForNetwork() } else { waitForNetwork(canChangeSource: false) }
      return
    }
    guard recoveryCount < 3 else {
      fail(ReaderError.explanation("连接中断，已保留播放位置。请检查网络后重试。"))
      return
    }
    recoveryCount += 1
    stableAfter = positionMs + 5000
    if case .credentials = failure, access != nil { reloadCredentials(); return }
    if case .decoding = failure, sessionPreference == .direct {
      fail(ReaderError.explanation("这段音频无法直放，请在更多中切换到自动选择或转码。"))
      return
    }
    if case .decoding = failure, lease.trackSelection == true, sessionPreference != .direct {
      forcedTrack = timeline.track(at: positionMs).id
    }
    let ms = min(positionMs, range.upperBound - 1)
    let attempt = recoveryCount
    clearOutput()
    state = .buffering
    publish()
    replace { player in
      if case .transport = failure { try await Task.sleep(for: .seconds(1 << (attempt - 1))) }
      do { try await player.select(at: ms) } catch let error as ReaderError where error.canRetry {
        try Task.checkCancellation()
        player.recover(.transport)
      }
    }
  }

  func finishSlice() {
    guard let slice, wantsPlayback else { return }
    let end = min(playbackBoundary ?? slice.endMs, range.upperBound)
    if positionMs + 2000 < end {
      // EOF while a manifest is still being produced or the network drops
      // cannot imply that the reader heard the missing tail.
      recover(.transport)
      return
    }
    let finished = outputId
    observeTime(end)
    guard finished == outputId, self.slice != nil, wantsPlayback else { return }
    transition(to: end)
  }

  func transition(to ms: Int64) {
    guard let timeline else { return }
    settle(readOutput: false)
    if case .chapter(let end) = sleep, ms >= end {
      if end > positionMs {
        // When an outro is skipped the audio engine is still before the
        // boundary. Resume from the boundary without charging the skipped tail.
        clearOutput()
        positionMs = end
        record(.seek)
      }
      endSleep()
      return
    }
    if ms >= range.upperBound {
      if positionMs < range.upperBound {
        positionMs = range.upperBound
        record(.seek)
      }
      if case .episodes(let remaining) = sleep {
        guard remaining > 1, queue.first?.selection != nil || moreFavorites else { endSleep(); return }
        // A remote page may fail or contain only stale favorites. Count
        // down only when a verified next favorite replaces the current one.
        if favoriteSource == nil { sleep = .episodes(remaining - 1) }
      } else if hasFollowing, settings?.automaticNext == false {
        resumeAtChapter = true
        clearOutput()
        pause()
        notice = "本项已播完，点播放可继续下一项。"
        return
      }
      if !hasFollowing { finishBedtime() }
      advanceQueue()
      return
    }
    let start = loop == nil ? min(skip?.start(in: timeline, at: ms) ?? ms, range.upperBound) : ms
    guard start < range.upperBound else { advanceQueue(); return }
    if start == positionMs, advanceIfStaged(at: start) { return }
    if start != positionMs, repositionCurrent(at: start) { return }
    let targetMayHaveChanged = advancedTarget
    clearOutput()
    if positionMs != start {
      positionMs = start
      record(.seek)
    }
    state = wantsPlayback ? .loading : .paused
    publish()
    replace { player in
      // A complete direct response already authorizes subsequent tracks.
      // Mixed formats and bounded HLS windows need a fresh selection.
      if !targetMayHaveChanged, let target = player.playback, target.mode == .direct,
        let next = try target.slice(at: start)
      {
        try await player.load(next, at: start)
      } else {
        try await player.select(at: start, transition: !targetMayHaveChanged)
      }
    }
  }
}

struct StagedTrack {
  let id: ReaderID
  let slice: any AudioWindow
  let access: MediaAccess?
  let playback: Playback?
}

extension ReaderPlayer {
  private func canStage(_ next: Int64) -> Bool {
    guard let timeline, state == .playing, wantsPlayback, next < timeline.durationMs,
      next > positionMs, next == slice?.endMs,
      next < range.upperBound || nextEpisode?.offsetMs == next
    else { return false }
    if let loop, next >= loop.end { return false }
    if case .chapter(let end) = sleep, end <= next { return false }
    if case .episodes(1) = sleep, next >= range.upperBound { return false }
    if next >= range.upperBound, settings?.automaticNext == false { return false }
    if loop == nil, let skip, skip.introSeconds > 0 || skip.outroSeconds > 0,
      timeline.chapterIndex(at: next - 1) != timeline.chapterIndex(at: next)
    {
      return false
    }
    return true
  }

  /// Existing direct resources do not change authorization. A new target can
  /// revoke old HLS segments, so require a complete buffer and use the old
  /// target ID as a server-side precondition before selecting another one.
  func prepareUpcoming() {
    guard !triedStaging, staged == nil, let slice, let timeline, let bound = outputId,
      canStage(slice.endMs), slice.endMs - positionMs <= Int64(12_000 * speed)
    else { return }
    let next = slice.endMs
    if let offline, let downloads {
      let track = timeline.track(at: next)
      guard track.offsetMs == next else { return }
      triedStaging = true
      prefetch = Task { [weak self] in
        guard let url = try? await downloads.file(offline.version, track: track, preloading: true), !Task.isCancelled,
          let self, outputId == bound, canStage(next), self.offline?.version == offline.version
        else { return }
        let id = ReaderID()
        if output.stage(.file(url), id: id) {
          staged = StagedTrack(id: id, slice: track, access: nil, playback: nil)
        }
      }
      return
    }
    guard networkAvailable, let access, access.expiresAt.timeIntervalSinceNow > 45,
      let playback, let lease = activeLease, lease.activeUntil.timeIntervalSinceNow > 20
    else { return }
    if playback.mode == .direct, let resource = try? playback.slice(at: next),
      resource.originMs == next, resource.resource.url.hasPrefix(access.path),
      let url = try? api.identity.origin.url(path: resource.resource.url)
    {
      triedStaging = true
      let permission = MediaAccess(
        url: url,
        cookieValue: access.cookieValue,
        expiresAt: access.expiresAt,
        path: access.path,
        local: access.local
      )
      stage(resource, permission: permission, description: playback)
      return
    }
    guard lease.trackSelection == true, output.fullyBuffered(through: slice.endMs - slice.originMs) else { return }
    triedStaging = true
    let point = timeline.position(at: next)
    let transcode = point.trackId == forcedTrack
    // Even when a response is lost the server may have moved its target.
    // A later foreground request must not assume the old ID is still current.
    advancedTarget = true
    prefetch = Task { [weak self, api] in
      do {
        try Task.checkCancellation()
        let selected = try await api.target(for: lease, at: point, ifCurrent: playback.targetId, forceHLS: transcode)
        try Task.checkCancellation()
        let ready = try await api.ready(selected)
        guard !Task.isCancelled, ready.timeline == timeline, ready.session.matches(lease),
          let resource = try ready.slice(at: next), resource.originMs == next
        else { return }
        let permission = try await api.mediaAccess(resource)
        guard let self, !Task.isCancelled, networkAvailable, outputId == bound, canStage(next),
          activeLease?.sessionId == lease.sessionId, self.playback?.targetId == playback.targetId
        else { return }
        stage(resource, permission: permission, description: ready)
      } catch {
        // A stale precondition or speculative fetch must not interrupt the
        // current audio. Transition performs a normal selection if necessary.
      }
    }
  }

  private func stage(_ resource: MediaSlice, permission: MediaAccess, description: Playback) {
    let id = ReaderID()
    if output.stage(.stream(permission), id: id) {
      staged = StagedTrack(id: id, slice: resource, access: permission, playback: description)
    }
  }

  private func advanceIfStaged(at ms: Int64) -> Bool {
    guard let staged, staged.slice.originMs == ms else { return false }
    if let access = staged.access {
      guard access.expiresAt.timeIntervalSinceNow > 10, access.local?.valid != false,
        let lease = activeLease, lease.activeUntil > Date(), staged.playback?.session.matches(lease) == true
      else { return false }
    } else {
      guard let offline, let downloads, downloads.allowed, downloads.books[offline.version]?.valid == true else {
        return false
      }
    }
    guard output.advance(to: staged.id) else { return false }
    self.staged = nil
    prefetch = nil
    advancedTarget = false
    triedStaging = false
    outputId = staged.id
    access = staged.access
    slice = staged.slice
    updatePlaybackBoundary()
    playback = staged.playback
    mode = staged.playback?.mode
    if timeline?.track(at: ms).id != forcedTrack { forcedTrack = nil }
    state = wantsPlayback ? .buffering : .paused
    if let access = staged.access { scheduleAuthorization(access, id: staged.id) }
    if wantsPlayback {
      do { try output.play(rate: speed); watchStall() } catch { fail(error); return true }
    }
    publish()
    return true
  }
}
