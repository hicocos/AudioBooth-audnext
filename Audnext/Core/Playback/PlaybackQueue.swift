import Foundation

/// Restoring a list never reserves a playback slot. Whole books use the site's
/// confirmed position (or the download's local position). A specific episode
/// can retain its own cursor without moving a different edition of the book.
struct SavedPlaybackQueue: Codable, Equatable, Sendable {
  static let file = "listening-queue.json"
  let current: PlayRequest
  let following: [PlayRequest]

  init(_ current: PlayRequest, following: [PlayRequest], cursor: Position?) {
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
    self.following = following
  }
}

extension ReaderPlayer {
  func replaceFollowing(_ entries: [PlayRequest], after entry: PlayRequest) {
    var seen: Set<CollectionMember> = [entry.id]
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
    sequenceOffset = 0
    queue = replacement
  }

  func restoreQueue(from files: DeviceFiles) {
    queueFiles = files
    do {
      guard let saved: SavedPlaybackQueue = try files.load(SavedPlaybackQueue.file) else { return }
      var seen: Set<CollectionMember> = [saved.current.id]
      guard !saved.current.itemId.isEmpty,
        saved.following.allSatisfy({ !$0.itemId.isEmpty && seen.insert($0.id).inserted })
      else { throw ReaderError.storage }
      savedQueue = saved
    } catch {
      notice = "上次的连播记录无法读取，仍可从书架继续播放。"
    }
  }

  func saveQueue() {
    guard let files = queueFiles, let current else { return }
    let point = timeline?.position(at: positionMs) ?? current.position
    let saved = SavedPlaybackQueue(current, following: queue, cursor: point)
    guard savedQueue != saved else { return }
    do {
      try files.save(saved, as: SavedPlaybackQueue.file)
      savedQueue = saved
    } catch { notice = ReaderError.message(error) }
  }

  func forgetQueue() {
    savedQueue = nil
    do { try queueFiles?.remove(SavedPlaybackQueue.file) } catch { notice = ReaderError.message(error) }
  }
}
