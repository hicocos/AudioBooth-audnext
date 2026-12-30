import Foundation

/// A gesture is valid only for the same item, edition and selected episode.
/// A seek may replace the output, so its transient AVPlayer ID is unsuitable.
struct SeekScope: Equatable, Sendable {
  let member: CollectionMember
  let sequence: ReaderID
  let version: ReaderID
}

struct SeekReturn: Equatable, Sendable {
  let scope: SeekScope
  let point: Position
  let changed: ContinuousClock.Instant
  var expires: ContinuousClock.Instant { changed.advanced(by: .seconds(12)) }
}

extension ReaderPlayer {
  var seekScope: SeekScope? {
    guard !awaitingPosition, let current, let timeline else { return nil }
    return SeekScope(member: current.id, sequence: sequenceID, version: timeline.mediaVersionId)
  }

  /// A bookmark or directory jump within the current episode can keep
  /// the exact output and queue. Never clamp a different episode into it.
  func jumpWithinCurrent(_ entry: PlayRequest) -> Bool {
    guard let point = entry.position, let current, entry.itemId == current.itemId,
      hasSession, resumeChoice == nil, entry.stream == nil || entry.stream == current.stream,
      entry.download == nil || entry.download == current.download,
      entry.selection == nil || entry.selection == current.selection,
      timeline?.contains(point) == true, (range.lowerBound..<range.upperBound).contains(point.bookMs)
    else { return false }
    userSeek(entry.startsChapter ? chapterStart(point.bookMs) : point.bookMs)
    if !wantsPlayback { resume() }
    return true
  }

  // Consecutive skip taps undo as one gesture. Internal seeks, loop passes,
  // skip rules and network recovery must not overwrite the original point.
  func userSeek(_ ms: Int64, now: ContinuousClock.Instant = .now) {
    guard let timeline, let scope = seekScope, resumeChoice == nil, range.upperBound > range.lowerBound else { return }
    let target = min(range.upperBound - 1, max(range.lowerBound, ms))
    let from = min(range.upperBound - 1, max(range.lowerBound, displayedMs))
    guard target != from || resumeAtChapter else { return }
    var origin = timeline.position(at: from)
    if let last = returnPoint, last.scope == scope,
      (Duration.zero...(.seconds(2))).contains(last.changed.duration(to: now))
    {
      origin = last.point
    }
    seek(target)
    guard scope == seekScope else { return }
    clearReturnPoint()
    guard abs(target - origin.bookMs) >= 1_000 else { return }
    rememberReturn(origin, at: now)
  }

  func rememberReturn(_ origin: Position, at now: ContinuousClock.Instant) {
    guard let scope = seekScope else { return }
    let back = SeekReturn(scope: scope, point: origin, changed: now)
    returnPoint = back
    returnTimeout = Task { [weak self] in
      do { try await Task.sleep(until: back.expires, clock: .continuous) } catch { return }
      if self?.returnPoint == back { self?.clearReturnPoint() }
    }
  }

  func undoSeek(_ point: SeekReturn, now: ContinuousClock.Instant = .now) {
    guard point == returnPoint else { return }
    clearReturnPoint()
    guard point.scope == seekScope, now < point.expires, timeline?.contains(point.point) == true,
      range.contains(point.point.bookMs), resumeChoice == nil
    else { return }
    seek(point.point.bookMs)
  }

  func clearReturnPoint() {
    returnTimeout?.cancel()
    returnTimeout = nil
    if returnPoint != nil { returnPoint = nil }
  }
}
