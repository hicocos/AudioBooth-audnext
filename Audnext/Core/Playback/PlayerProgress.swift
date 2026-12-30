import Foundation

extension ReaderPlayer {
  /// A long pause releases the playback slot. Refresh the inactive display
  /// without opening a new session or writing an event. A seek or a later
  /// response always wins over this read, including a seek to the same point.
  func refreshPausedPosition() async {
    guard let entry = current, entry.position == nil, entry.selection == nil, entry.download == nil,
      let layout = timeline, let minimum = releasedRevision, positionMs < layout.durationMs
    else { return }
    let previous = positionMs
    let operation = generation
    let previousSave = progress.lastSaved
    func eligible() -> Bool {
      state == .paused && !hasSession && !opening && !wantsPlayback && !interruptionResume
        && !waitingForConnection && !resumeAtChapter && sleep == nil && pausedSeek == nil
        && generation == operation && current == entry && positionMs == previous
        && timeline?.mediaVersionId == layout.mediaVersionId && progress.lastSaved == previousSave
        && networkAvailable && progress.connected && !Task.isCancelled
        && !progress.branches.values.contains {
          $0.lease.itemId == entry.itemId && ($0.pending || progress.unsaved.contains($0.id))
        }
    }
    guard eligible() else { return }
    let token = ReaderID()
    pausedRefresh = token
    guard let remote = try? await api.progress(entry.itemId), pausedRefresh == token, eligible(),
      remote.revision >= minimum, let point = remote.position, layout.contains(point)
    else { return }
    releasedRevision = remote.revision
    if previous != point.bookMs {
      positionMs = point.bookMs
      notice = "已同步其他设备的续听位置 · \(ListeningTime.clock(point.bookMs))"
    }
  }

  func watchCompletion(_ item: ReaderID, cached: Int64? = nil) {
    guard settings?.markCompleted == true, current?.selection == nil else { return }
    // An unknown baseline can only update revision zero, never undo an
    // explicit choice made on another device.
    completionRevision = progress.completions[item]?.revision ?? cached ?? 0
    guard networkAvailable else { return }
    completionProbe = Task { [weak self, api] in
      guard let value = try? await api.completion(item), !Task.isCancelled,
        let self, current?.itemId == item, completionRevision != nil
      else { return }
      progress.observeCompletion(value)
      completionRevision = value.completed ? nil : value.revision
    }
  }

  func manualCompletion(_ item: ReaderID) {
    guard current?.itemId == item else { return }
    completionProbe?.cancel()
    completionRevision = nil
  }

  func receive(_ event: AudioEvent, id: ReaderID) {
    guard outputId == id, let slice else { return }
    switch event {
    case .playing:
      guard wantsPlayback else { output.pause(); return }
      guard state != .playing || playEventNeeded else { return }
      if preparation != nil, sleep != nil, sleepOrigin == nil { captureStart() }
      preparation = nil
      awaitingFirstPlayback = false
      if initialSeekPending {
        initialSeekPending = false
        record(.seek)
      }
      state = .playing
      if playEventNeeded {
        record(.play)
        playEventNeeded = false
      }
      if meter == nil { meter = ListeningMeter(at: positionMs, speed: speed) }
      publish()
    case .buffering:
      guard wantsPlayback, state != .buffering else { return }
      settle()
      state = .buffering
      publish()
      watchStall()
    case .processing(let availability): processing = availability
    case .time(let ms):
      guard wantsPlayback else { return }
      let time = min(range.upperBound, slice.bookTime(ms))
      guard time > positionMs else { return }
      // A stall notification can arrive after the final KVO state change.
      if state == .buffering { receive(.playing, id: id) }
      guard state == .playing, outputId == id else { return }
      if watchedOutput == id { stallDeadline = .now.advanced(by: .seconds(18)) }
      observeTime(time)
    case .ended:
      // A periodic tick can restart an interval before AVFoundation posts
      // the item's end notification. During the new seek there is no valid
      // media clock yet, even though the underlying item is still the same.
      guard let ms = output.mediaMs, wantsPlayback else { return }
      observeTime(min(range.upperBound, slice.bookTime(ms)))
      if outputId == id { finishSlice() }
    case .failed(let reason):
      recover(reason)
    }
  }

  func publish() {
    updateSleepGain()
    guard let book, hasSession else { return }
    lastNowPlayingSecond = positionMs / 1000
    if supportsFavorites && networkAvailable, let timeline {
      let track = timeline.track(at: min(displayedMs, range.upperBound - 1)).id
      hearts.select(item: book.id, version: timeline.mediaVersionId, track: track, verified: favoriteSource?.approved)
      if favoriteSource?.approved != nil { favoriteSource?.approved = nil }
    } else if hearts.target != nil {
      hearts.reset()
    }
    let grouped = current?.selection != nil || !queue.isEmpty || sequenceOffset > 0
    let index = grouped ? sequenceOffset : timeline?.chapterIndex(at: displayedMs) ?? 0
    let count = grouped ? sequenceOffset + queue.count + 1 : timeline?.sections.count ?? 1
    output.update(
      PlayingInfo(
        item: book.id,
        sequenceID: sequenceID,
        selection: current?.id ?? CollectionMember(book.id),
        hasNext: canNext || settings?.remoteSkips == true,
        title: privateLockScreen ? "Audnext" : book.title,
        chapter: privateLockScreen ? nil : chapter?.title,
        author: privateLockScreen ? "" : book.author,
        durationMs: range.upperBound - range.lowerBound,
        positionMs: positionMs - range.lowerBound,
        speed: speed,
        seekStep: seekStep,
        backStep: backStep,
        playing: state == .playing,
        online: networkAvailable,
        cover: privateLockScreen ? nil : book.cover,
        bookmarkTarget: systemBookmarkTarget,
        favoriteTarget: privateLockScreen ? nil : hearts.target,
        favorite: !privateLockScreen && hearts.active == true,
        queueIndex: privateLockScreen ? 0 : index,
        queueCount: privateLockScreen ? 1 : count
      )
    )
  }

  func record(
    _ action: PlaybackAction,
    at ms: Int64? = nil,
    listenedMs: Int64? = nil,
    heardRange: Range<Int64>? = nil,
    localTime: Date = Date()
  ) {
    guard let timeline, let book else { return }
    // Intro skipping, resume rewind or a drag may position a buffering
    // item several times. Only the final audible point belongs in history.
    if awaitingFirstPlayback, action == .seek {
      initialSeekPending = true
      return
    }
    hasRecorded = true
    if current?.selection != nil || action == .play || resumeAtChapter { saveQueue() }
    let instant = ms ?? positionMs
    // The player's end position is exclusive. In a selection the next
    // millisecond may be an unrelated, unselected episode. Persist the
    // last audible instant until the next entry really starts.
    let saved = current?.selection == nil ? instant : min(instant, range.upperBound - 1)
    let position = timeline.position(at: saved)
    if action == .listen, saved < instant, let lease = syncLease,
      let branch = progress.branches[lease.branchId], position == branch.last
    {
      return
    }
    journal?.record(action, book: book, point: position, heard: listenedMs, heardRange: heardRange, now: localTime)
    var queued = false
    if let lease = syncLease, offline == nil || lease.syncDeadlineAt > Date() {
      do {
        let atBookEnd =
          settings?.markCompleted == true && current?.selection == nil
          && (action == .stop || action == .pause) && position.bookMs == timeline.durationMs
        try progress.record(
          action,
          at: position,
          listenedMs: listenedMs,
          lease: lease,
          title: book.title,
          offline: offline != nil,
          finishWithRevision: atBookEnd ? completionRevision : nil
        )
        if atBookEnd { completionRevision = nil }
        queued = true
        if action == .listen || action == .seek { progress.schedule(lease.branchId) }
      } catch {
        notice = ReaderError.message(error)
      }
    }
    if offline != nil {
      do { try downloads?.savePosition(position, synced: queued) } catch { notice = ReaderError.message(error) }
    }
  }

  private func save(_ marks: [ListeningMeter.Mark]) {
    guard !marks.isEmpty else { return }
    let now = Date()
    var remaining = marks.reduce(Int64(0)) { $0 + ($1.listenedMs ?? 0) }
    for mark in marks {
      remaining -= mark.listenedMs ?? 0
      if let segment = mark.heardRange, sleepOrigin != nil { rememberBedtimeSegment(segment) }
      record(
        mark.action,
        at: mark.bookMs,
        listenedMs: mark.listenedMs,
        heardRange: mark.heardRange,
        localTime: now.addingTimeInterval(-Double(remaining) / 1000)
      )
    }
  }

  func settle(readOutput: Bool = true) {
    if readOutput, meter != nil, let mediaMs = output.mediaMs, let slice {
      let time = min(range.upperBound, slice.bookTime(mediaMs))
      if time > positionMs {
        positionMs = time
        save(meter?.sample(at: time) ?? [])
      }
    }
    save(meter?.finish() ?? [])
    meter = nil
  }

  func checkpoint() {
    guard hasSession else { return }
    settle()
    if state == .playing { meter = ListeningMeter(at: positionMs, speed: speed) }
    if let lease = syncLease { progress.schedule(lease.branchId) }
    publish()
  }

  func observeTime(_ ms: Int64) {
    guard let timeline, ms >= positionMs, wantsPlayback else { return }
    guard localPlaybackAuthorized() else { return }
    let previous = positionMs
    let oldChapter = chapter
    let target = min(range.upperBound, ms)
    if case .chapter(let end) = sleep, target >= end {
      positionMs = end
      save(meter?.sample(at: end) ?? [])
      settle(readOutput: false)
      endSleep()
      return
    }
    if let loop, target >= loop.end {
      if let next = loop.next {
        positionMs = loop.end
        save(meter?.sample(at: loop.end) ?? [])
        settle(readOutput: false)
        self.loop = next
        seek(loop.start)
        return
      }
      self.loop = nil
    }
    positionMs = target
    if sleep != nil { updateSleepGain() }
    save(meter?.sample(at: target) ?? [])
    if let stableAfter, target >= stableAfter {
      recoveryCount = 0
      reopenedLease = false
      self.stableAfter = nil
    }
    if target / 1000 != lastNowPlayingSecond { publish() }
    if target == range.upperBound { transition(to: target); return }
    if loop == nil, let skip {
      if let oldChapter {
        let end = skip.audibleRange(of: oldChapter).upperBound
        if previous < end, target >= end, end < oldChapter.endMs {
          transition(to: oldChapter.endMs)
          return
        }
      }
      if let chapter, oldChapter?.id != chapter.id, target >= chapter.startMs,
        skip.start(in: timeline, at: target) > target
      {
        transition(to: target)
        return
      }
    }
    if let slice, target >= slice.endMs { transition(to: slice.endMs) } else { prepareUpcoming() }
  }
}
