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
  // Only an unedited "play downloaded" list may pick up audio that
  // finishes while this reader is away. Legacy snapshots remain fixed.
  fileprivate(set) var growingDownload: ReaderID?
  fileprivate var snapshotId: ReaderID?
  fileprivate var count: Int { (preceding?.count ?? 0) + 1 + following.count }

  /// Home may resume the selection only when its saved cursor agrees with
  /// the site's continue card, including an exact prior sleep boundary.
  func matches(_ recent: ContinuingBook) -> Bool {
    let position = recent.position
    guard recent.preview?.versionMatches != false, current.itemId == recent.id,
      current.download == nil || current.download == position.mediaVersionId
    else { return false }
    guard let selection = current.selection else { return count > 1 }
    guard selection.version == position.mediaVersionId else { return false }
    if let cursor = current.position { return cursor == position && selection.track.id == position.trackId }
    guard let last = preceding?.last, last.itemId == current.itemId, let ended = last.selection,
      ended.version == selection.version, ended.track.id == position.trackId,
      position.trackMs >= 0, position.trackMs <= position.bookMs,
      position.bookMs - position.trackMs == ended.track.offsetMs, ended.track.durationMs > 0
    else { return false }
    return position.trackMs == ended.track.durationMs - 1
  }

  init(_ current: PlayRequest, following: [PlayRequest], cursor: Position?, preceding: [PlayRequest] = []) {
    let point: Position? = cursor.flatMap { position in
      guard let selection = current.selection, selection.version == position.mediaVersionId,
        selection.track.id == position.trackId, position.trackMs >= 0, position.trackMs < selection.track.durationMs,
        position.bookMs >= position.trackMs, position.bookMs - position.trackMs == selection.track.offsetMs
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

  /// Load the immutable sequence and its small cursor in the background
  /// alongside the download inventory, before installing the reader.
  static func read(from files: DeviceFiles) throws -> Self? {
    guard var saved: Self = try files.load(file) else { return nil }
    var seen = Set<CollectionMember>()
    func accepted(_ item: PlayRequest) -> Bool {
      guard !item.itemId.isEmpty, seen.insert(item.id).inserted else { return false }
      if let selection = item.selection {
        let track = selection.track
        guard !selection.version.isEmpty, !track.id.isEmpty, track.ordinal > 0,
          track.offsetMs >= 0, track.durationMs > 0, track.offsetMs <= Int64.max - track.durationMs,
          item.download == nil || item.download == selection.version
        else { return false }
      }
      return true
    }
    guard accepted(saved.current), (saved.preceding ?? []).allSatisfy(accepted),
      saved.following.allSatisfy(accepted)
    else { throw ReaderError.storage }
    if let version = saved.growingDownload {
      func matchesVersion(_ entry: PlayRequest) -> Bool {
        entry.download == version && entry.selection?.version == version && entry.itemId == saved.current.itemId
      }
      if !matchesVersion(saved.current) || !(saved.preceding ?? []).allSatisfy(matchesVersion)
        || !saved.following.allSatisfy(matchesVersion)
      {
        saved.growingDownload = nil
      }
    }
    if saved.snapshotId != nil, let cursor: Cursor = try? files.load(Cursor.file) {
      return saved.applying(cursor)
    }
    return saved
  }

  /// A large, unchanged sequence is immutable on disk. A new list gets
  /// a new snapshot ID, so a crash between two writes cannot mix queues.
  fileprivate struct Cursor: Codable {
    static let file = "listening-cursor.json"
    let snapshotId: ReaderID
    let index: Int
    let entry: PlayRequest
  }

  fileprivate func applying(_ cursor: Cursor) -> Self {
    guard snapshotId == cursor.snapshotId, (0..<count).contains(cursor.index) else { return self }
    let entries = (preceding ?? []) + [current.inSequence] + following
    let selected = entries[cursor.index]
    guard selected.id == cursor.entry.id, selected.selection == cursor.entry.selection,
      cursor.entry.download == nil || cursor.entry.download == selected.download
        || cursor.entry.download == selected.selection?.version
    else { return self }
    var restored = Self(
      cursor.entry,
      following: Array(entries.dropFirst(cursor.index + 1)),
      cursor: cursor.entry.position,
      preceding: Array(entries.prefix(cursor.index))
    )
    restored.snapshotId = snapshotId
    restored.growingDownload = growingDownload
    return restored
  }
}

extension PlayRequest {
  static func matching(_ term: String, in entries: [PlayRequest]) async throws -> [PlayRequest] {
    let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return entries }
    var result: [PlayRequest] = []
    let ordinal = Int(query.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? query)
    for (index, entry) in entries.enumerated() {
      if index.isMultiple(of: 64) { try Task.checkCancellation() }
      if entry.title.localizedStandardContains(query)
        || entry.selection?.track.title.localizedStandardContains(query) == true
        || (ordinal != nil && entry.selection?.track.ordinal == ordinal)
      {
        result.append(entry)
      }
    }
    return result
  }

  // Manual selection of an earlier episode should open at its own start,
  // even if the previous visit began at a restored cursor.
  var inSequence: PlayRequest {
    PlayRequest(itemId, title: title, selection: selection, download: download, stream: stream)
  }
}

struct QueueAnchor: Equatable, Sendable {
  let sequence: ReaderID
  let current: CollectionMember
}

struct QueueEdit: Sendable {
  let anchor: QueueAnchor
  fileprivate let previous: [PlayRequest]
  fileprivate let favorites: FavoriteSource?
  fileprivate let growing: Bool
  fileprivate let shortenedTimer: SleepPlan?
  fileprivate let sleepRevision: ReaderID
}

enum QueuePlacement: Sendable {
  case next, end
}

extension ReaderPlayer {
  var queueAnchor: QueueAnchor? {
    current.map { QueueAnchor(sequence: sequenceID, current: $0.id) }
  }

  /// The editable queue is local to this player. Never change the source
  /// reading list, favorites or the position of the track already playing.
  @discardableResult
  func editUpcoming(_ id: CollectionMember, playNext: Bool) -> QueueEdit? {
    guard let index = queue.firstIndex(where: { $0.id == id }),
      !playNext || index > 0
    else { return nil }
    var next = queue
    let entry = next.remove(at: index)
    if playNext { next.insert(entry, at: 0) }
    return applyUpcoming(next)
  }

  /// A SwiftUI move uses offsets from the pre-move list. Never apply a
  /// delayed drag or clear confirmation to a different episode's queue.
  func moveUpcoming(_ source: IndexSet, to destination: Int, at anchor: QueueAnchor) -> QueueEdit? {
    guard queueAnchor == anchor, !source.isEmpty, (0...queue.count).contains(destination),
      source.allSatisfy(queue.indices.contains)
    else { return nil }
    let entries = source.map { queue[$0] }
    var remainder = queue.indices.compactMap { source.contains($0) ? nil : queue[$0] }
    let index = destination - source.count(in: 0..<destination)
    remainder.insert(contentsOf: entries, at: index)
    return applyUpcoming(remainder)
  }

  func clearUpcoming(at anchor: QueueAnchor) -> QueueEdit? {
    guard queueAnchor == anchor else { return nil }
    return applyUpcoming([])
  }

  func undoQueueEdit(_ edit: QueueEdit) {
    guard edit.anchor == queueAnchor else { return }
    // Even a new timer with the same displayed count is a separate choice.
    let restore = sleepRevision == edit.sleepRevision ? edit.shortenedTimer : nil
    guard applyUpcoming(edit.previous, restoring: edit.favorites, growing: edit.growing) != nil else { return }
    if edit.growing, let version = current?.download {
      // A file may have finished after the temporary edit froze this list.
      refreshDownloadedQueue(version)
    }
    if let restore {
      sleep = restore
      clampQueueTimer()
    }
  }

  private func applyUpcoming(
    _ replacement: [PlayRequest],
    restoring: FavoriteSource? = nil,
    growing: Bool = false
  ) -> QueueEdit? {
    guard let current, replacement != queue || restoring != nil || (replacement.isEmpty && moreFavorites) else {
      return nil
    }
    let favorites = favoriteSource
    let wasGrowing = growingSelection == sequenceID
    let timer = sleep
    if checkingFavorites, favoriteRetry?.ended == true { pause() }
    let old = queue
    replaceFollowing(replacement, after: current, precededBy: preceding, growing: growing, favorites: restoring)
    clampQueueTimer()
    publish()
    return QueueEdit(
      anchor: QueueAnchor(sequence: sequenceID, current: current.id),
      previous: old,
      favorites: favorites,
      growing: wasGrowing,
      shortenedTimer: timer != sleep ? timer : nil,
      sleepRevision: sleepRevision
    )
  }

  /// Preserve history and the playing source. Adding an existing upcoming
  /// entry as "next" moves it, retaining any explicit offline preference.
  func enqueue(_ entries: [PlayRequest], placement: QueuePlacement, at anchor: QueueAnchor) throws -> Int {
    guard let current, queueAnchor == anchor, resumeChoice == nil else {
      throw ReaderError.explanation("播放内容已切换，请重新选择。")
    }
    var seen = Set(preceding.map(\.id))
    seen.insert(current.id)
    let existing = Dictionary(queue.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var additions: [PlayRequest] = []
    for item in entries where seen.insert(item.id).inserted {
      guard !item.itemId.isEmpty else { throw ReaderError.invalidResponse }
      if let known = existing[item.id] {
        if placement == .next { additions.append(known) }
        continue
      }
      let request = item.inSequence
      if request.download != nil {
        guard let copy = downloads?.localMatch(request), copy.covers(request) else {
          throw ReaderError.missingTrack
        }
      }
      additions.append(request)
    }
    guard !additions.isEmpty else { return 0 }
    let next = placement == .next ? additions + queue.filter { !seen.contains($0.id) } : queue + additions
    return applyUpcoming(next) == nil ? 0 : additions.count
  }

  func collectionMembers(fromCurrent: Bool, tracks: Bool) throws -> [CollectionMember] {
    guard let current else { throw ReaderError.unavailable }
    let entries = (fromCurrent ? [] : preceding) + [current] + queue
    guard tracks || !entries.contains(where: { $0.selection != nil }) else {
      throw ReaderError.explanation("这个站点的书单暂不支持单集。")
    }
    return entries.map(\.id)
  }

  func clampQueueTimer() {
    guard !moreFavorites else { return }
    guard case .episodes(let count) = sleep, current?.selection != nil else { return }
    // Preserve the original bedtime marker when editing future entries.
    let limit = 1 + queue.prefix(98).prefix { $0.selection != nil }.count
    if count > limit { sleep = .episodes(limit) }
  }

  func replaceFollowing(
    _ entries: [PlayRequest],
    after entry: PlayRequest,
    precededBy earlier: [PlayRequest],
    growing: Bool = false,
    favorites: FavoriteSource? = nil
  ) {
    cancelFavoriteCheck()
    favoriteSource = favorites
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
    growingSelection = growing ? sequenceID : nil
    preceding = history
    queue = replacement
  }

  func restoreQueue(from files: DeviceFiles, inventory: DownloadInventory? = nil) {
    do {
      guard files.folder.lastPathComponent == api.identity.deviceKey else { throw ReaderError.storage }
      queueFiles = files
      if let inventory {
        guard inventory.owner == api.identity.deviceKey, inventory.folder == files.folder else {
          throw ReaderError.storage
        }
        savedQueue = try inventory.playback.get()
      } else {
        savedQueue = try SavedPlaybackQueue.read(from: files)
      }
    } catch {
      notice = "上次的连播记录无法读取，仍可从书架继续播放。"
    }
  }

  func saveQueue() {
    guard !awaitingFirstPlayback, queueFiles != nil, let current else { return }
    if resumeAtChapter, timeline != nil, positionMs >= range.upperBound,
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
    guard let files = queueFiles else { return }
    var updated = saved
    if growingSelection == sequenceID, saved.current.selection != nil {
      updated.growingDownload = saved.current.download
    }
    do {
      if let previous = savedQueue, previous.snapshotId == sequenceID, previous.count == saved.count {
        let index = saved.preceding?.count ?? 0
        guard previous.current != saved.current || index != (previous.preceding?.count ?? 0) else { return }
        let cursor = SavedPlaybackQueue.Cursor(snapshotId: sequenceID, index: index, entry: saved.current)
        try files.save(cursor, as: SavedPlaybackQueue.Cursor.file)
        updated.snapshotId = sequenceID
      } else {
        guard savedQueue != updated else { return }
        if saved.count >= 64 { updated.snapshotId = sequenceID }
        try files.save(updated, as: SavedPlaybackQueue.file)
        try? files.remove(SavedPlaybackQueue.Cursor.file)
      }
      savedQueue = updated
    } catch { notice = ReaderError.message(error) }
  }

  func removeDownloadedEntries(_ version: ReaderID) {
    // The saved list and the one being prepared can refer to different
    // downloads. Deleting one must not resurrect it on a later cancel.
    if current == nil || awaitingFirstPlayback, let saved = savedQueue {
      if saved.current.download == version {
        forgetQueue()
      } else {
        let earlier = (saved.preceding ?? []).filter { $0.download != version }
        let following = saved.following.filter { $0.download != version }
        if earlier.count != (saved.preceding?.count ?? 0) || following.count != saved.following.count {
          persist(
            SavedPlaybackQueue(saved.current, following: following, cursor: saved.current.position, preceding: earlier)
          )
        }
      }
    }
    if let current {
      if current.download == version { endPlayback(keepList: awaitingFirstPlayback); return }
      let earlier = preceding.filter { $0.download != version }
      let following = queue.filter { $0.download != version }
      guard earlier.count != preceding.count || following.count != queue.count else { return }
      replaceFollowing(following, after: current, precededBy: earlier)
      clampQueueTimer()
      publish()
    }
  }

  func forgetQueue() {
    savedQueue = nil
    try? queueFiles?.remove(SavedPlaybackQueue.Cursor.file)
    do { try queueFiles?.remove(SavedPlaybackQueue.file) } catch { notice = ReaderError.message(error) }
  }
}
