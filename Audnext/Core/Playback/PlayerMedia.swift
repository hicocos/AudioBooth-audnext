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
    if wantsPlayback {
      try output.play(rate: speed)
      watchStall()
    }
    publish()
    scheduleAuthorization(permission, id: id)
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
    clearOutput()
    state = .buffering
    replace { player in try await player.load(slice, at: ms, replacing: access) }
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

  func watchStall() {
    stallTask?.cancel()
    let id = outputId
    stallTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(18)) } catch { return }
      guard let self, outputId == id, wantsPlayback, state == .buffering else { return }
      recover(.transport)
    }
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
    if canChangeSource && switchToLocalCopy() { return }
    waitingForConnection = true
    state = .buffering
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
      play(entry, then: queue)
    }
  }

  func recover(_ failure: AudioFailure) {
    if offline != nil {
      fail(ReaderError.explanation("本机音频无法解码，请检查下载或尝试在线播放。"))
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
    if case .decoding = failure, lease.trackSelection == true {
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
    let end = min(slice.endMs, range.upperBound)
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
        guard remaining > 1, queue.first?.selection != nil else { endSleep(); return }
        sleep = .episodes(remaining - 1)
      }
      advanceQueue()
      return
    }
    let start = min(skip?.start(in: timeline, at: ms) ?? ms, range.upperBound)
    guard start < range.upperBound else { advanceQueue(); return }
    if start == positionMs, advanceIfStaged(at: start) { return }
    if start != positionMs, repositionFile(at: start) { return }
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
      if let target = player.playback, target.mode == .direct, let next = try target.slice(at: start) {
        try await player.load(next, at: start)
      } else {
        try await player.select(at: start, transition: true)
      }
    }
  }
}

struct StagedTrack {
  let id: ReaderID
  let slice: MediaSlice
  let access: MediaAccess
}

extension ReaderPlayer {
  /// Only an already authorized direct track may be read ahead. Choosing a
  /// new target could invalidate the HLS segments that are still playing.
  func prepareUpcoming() {
    guard !triedStaging, staged == nil, let slice, let access, let playback,
      playback.mode == .direct, state == .playing, networkAvailable,
      slice.endMs - positionMs <= Int64(15_000 * speed), access.expiresAt.timeIntervalSinceNow > 45,
      slice.endMs < range.upperBound || nextEpisode?.offsetMs == slice.endMs
    else { return }
    triedStaging = true
    if case .chapter(let end) = sleep, end <= slice.endMs { return }
    if case .episodes(1) = sleep, slice.endMs >= range.upperBound { return }
    let next = slice.endMs
    guard let resource = try? playback.slice(at: next), resource.originMs == next,
      resource.resource.url.hasPrefix(access.path),
      let url = try? api.identity.origin.url(path: resource.resource.url)
    else { return }
    let permission = MediaAccess(
      url: url,
      cookieValue: access.cookieValue,
      expiresAt: access.expiresAt,
      path: access.path,
      local: access.local
    )
    let id = ReaderID()
    if output.stage(.stream(permission), id: id) {
      staged = StagedTrack(id: id, slice: resource, access: permission)
    }
  }

  private func advanceIfStaged(at ms: Int64) -> Bool {
    guard let staged, staged.slice.originMs == ms, staged.access.expiresAt.timeIntervalSinceNow > 10,
      output.advance(to: staged.id)
    else { return false }
    self.staged = nil
    triedStaging = false
    outputId = staged.id
    access = staged.access
    slice = staged.slice
    state = wantsPlayback ? .buffering : .paused
    scheduleAuthorization(staged.access, id: staged.id)
    if wantsPlayback {
      do { try output.play(rate: speed); watchStall() } catch { fail(error); return true }
    }
    publish()
    return true
  }
}
