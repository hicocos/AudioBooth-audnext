import Foundation

/// Restoring a list never reserves a playback slot. Whole books use the site's
/// confirmed position (or the download's local position). A specific episode
/// can retain its own cursor without moving a different edition of the book.
struct SavedPlaybackQueue: Codable, Equatable, Sendable {
  static let file = "listening-queue.json"
  let current: PlayRequest
  let following: [PlayRequest]
  // Older on-device queues contain only the current and following items.
  let preceding: [PlayRequest]?

  init(_ current: PlayRequest, following: [PlayRequest], cursor: Position?, preceding: [PlayRequest] = []) {
    let point: Position? = cursor.flatMap { position in
      guard let selection = current.selection, selection.version == position.mediaVersionId,
        selection.track.id == position.trackId, position.trackMs >= 0, position.trackMs < selection.track.durationMs
      else { return nil }
      return position
    }
    self.current = PlayRequest(
      current.itemId,
      title: current.title,
      selection: current.selection,
      position: point,
      download: current.download
    )
    self.preceding = preceding.isEmpty ? nil : preceding
    self.following = following
  }
}

extension PlayRequest {
  // Manual selection of an earlier episode should open at its own start,
  // even if the previous visit began at a restored cursor.
  var inSequence: PlayRequest {
    PlayRequest(itemId, title: title, selection: selection, download: download, stream: stream)
  }
}

extension ReaderPlayer {
  func replaceFollowing(_ entries: [PlayRequest], after entry: PlayRequest, precededBy earlier: [PlayRequest]) {
    var seen: Set<CollectionMember> = [entry.id]
    let history = earlier.filter { seen.insert($0.id).inserted }
    let replacement = entries.filter { seen.insert($0.id).inserted }
    if entry.selection != nil, queue.first != replacement.first {
      prefetch?.cancel()
      prefetch = nil
      staged = nil
      output.discardUpcoming()
      // If a speculative request changed the target, only a fresh
      // foreground selection can safely continue the session.
      triedStaging = advancedTarget
    }
    sequenceID = ReaderID()
    preceding = history
    queue = replacement
  }

  func restoreQueue(from files: DeviceFiles) {
    queueFiles = files
    do {
      guard let saved: SavedPlaybackQueue = try files.load(SavedPlaybackQueue.file) else { return }
      var seen: Set<CollectionMember> = [saved.current.id]
      guard !saved.current.itemId.isEmpty,
        (saved.preceding ?? []).allSatisfy({ !$0.itemId.isEmpty && seen.insert($0.id).inserted }),
        saved.following.allSatisfy({ !$0.itemId.isEmpty && seen.insert($0.id).inserted })
      else { throw ReaderError.storage }
      savedQueue = saved
    } catch {
      notice = "上次的连播记录无法读取，仍可从书架继续播放。"
    }
  }

  func saveQueue() {
    guard queueFiles != nil, let current else { return }
    if resumeAtChapter, current.selection != nil, timeline != nil, positionMs >= range.upperBound,
      let next = queue.first
    {
      // Reopening the app should continue at the next selected episode.
      // It may be non-adjacent or in an entirely different book.
      persist(
        SavedPlaybackQueue(
          next,
          following: Array(queue.dropFirst()),
          cursor: next.position,
          preceding: preceding + [current.inSequence]
        )
      )
      return
    }
    let point = timeline?.position(at: positionMs) ?? current.position
    persist(SavedPlaybackQueue(current, following: queue, cursor: point, preceding: preceding))
  }

  private func persist(_ saved: SavedPlaybackQueue) {
    guard let files = queueFiles, savedQueue != saved else { return }
    do {
      try files.save(saved, as: SavedPlaybackQueue.file)
      savedQueue = saved
    } catch { notice = ReaderError.message(error) }
  }

  func removeDownloadedEntries(_ version: ReaderID) {
    if let current {
      if current.download == version { stop(); return }
      let earlier = preceding.filter { $0.download != version }
      let following = queue.filter { $0.download != version }
      guard earlier.count != preceding.count || following.count != queue.count else { return }
      replaceFollowing(following, after: current, precededBy: earlier)
      if case .episodes(let count) = sleep { setSleep(chapters: count) }
      publish()
    } else if let saved = savedQueue {
      if saved.current.download == version { forgetQueue(); return }
      persist(
        SavedPlaybackQueue(
          saved.current,
          following: saved.following.filter { $0.download != version },
          cursor: saved.current.position,
          preceding: (saved.preceding ?? []).filter { $0.download != version }
        )
      )
    }
  }

  func forgetQueue() {
    savedQueue = nil
    do { try queueFiles?.remove(SavedPlaybackQueue.file) } catch { notice = ReaderError.message(error) }
  }
}
