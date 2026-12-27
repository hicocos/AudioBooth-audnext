import Foundation

/// Track ordinals are one-based and local to one validated, immutable media
/// version. Keep the original manifest and book clock even for sparse copies.
struct DownloadSelection: Codable, Equatable, Sendable {
  let requested: Set<Int>
  var ready: Set<Int>
  let bytes: Int64

  init(_ ordinals: Set<Int>, ready: Set<Int> = [], manifest: DownloadManifest) throws {
    guard !ordinals.isEmpty, ready.isSubset(of: ordinals) else { throw ReaderError.invalidResponse }
    self.requested = ordinals
    self.ready = ready
    bytes = try Self.size(ordinals, in: manifest)
  }

  static func size(_ ordinals: Set<Int>, in manifest: DownloadManifest) throws -> Int64 {
    var size: Int64 = 0
    for ordinal in ordinals {
      guard ordinal > 0, ordinal <= manifest.files.count else { throw ReaderError.invalidResponse }
      let bytes = manifest.files[ordinal - 1].lengthBytes
      guard bytes > 0, size <= Int64.max - bytes else { throw ReaderError.invalidResponse }
      size += bytes
    }
    return size
  }

  func validate(_ manifest: DownloadManifest, downloaded: Int64, complete: Bool) throws {
    guard !requested.isEmpty, ready.isSubset(of: requested),
      bytes == (try Self.size(requested, in: manifest)),
      (try Self.size(ready, in: manifest)) <= downloaded,
      !complete || ready == requested
    else { throw ReaderError.invalidResponse }
  }
}

extension OfflineBook {
  var targetBytes: Int64 { selection?.bytes ?? total }
  var requestedCount: Int { selection?.requested.count ?? manifest.files.count }
  var canExtend: Bool {
    guard let selection, status == .ready || status == .incomplete else { return false }
    return selection.requested.count < manifest.files.count
  }
  var hasLocalAudio: Bool {
    if status == .ready { return downloaded == targetBytes && targetBytes > 0 }
    guard status == .incomplete || (status == .damaged && damagedTracks?.isEmpty == false) else { return false }
    return selection?.ready.isEmpty == false
  }

  func includes(_ track: Track) -> Bool {
    guard track.ordinal > 0, track.ordinal <= manifest.timeline.tracks.count else { return false }
    let source = manifest.timeline.tracks[track.ordinal - 1]
    guard source.id == track.id, source.offsetMs == track.offsetMs, source.durationMs == track.durationMs else {
      return false
    }
    return selection?.ready.contains(track.ordinal) ?? (status == .ready)
  }

  // Streaming a whole book must never silently turn into playing a few
  // downloaded tracks. Only a direct request for local playback expands them.
  func covers(_ request: PlayRequest) -> Bool {
    guard request.itemId == book.id, request.download == nil || request.download == id else { return false }
    if let entry = request.selection { return entry.version == id && includes(entry.track) }
    return selection == nil
  }

  mutating func choose(_ ids: Set<ReaderID>?) throws {
    let tracks = manifest.timeline.tracks
    let chosen: Set<Int>
    if let ids {
      let ordinals = Set(tracks.lazy.filter { ids.contains($0.id) }.map(\.ordinal))
      guard !ordinals.isEmpty, ordinals.count == ids.count else { throw ReaderError.mediaChanged }
      chosen = ordinals
    } else {
      chosen = Set(1...tracks.count)
    }
    let merged = (selection?.requested ?? []).union(chosen)
    if merged.count == tracks.count && selection == nil { return }
    guard merged != selection?.requested else { return }
    transferId = nil
    selection = try DownloadSelection(merged, ready: selection?.ready ?? [], manifest: manifest)
    status = .incomplete
  }

  /// Only isolate failures for files that had already been promoted.
  /// All other files still pass their normal license and hash checks.
  mutating func isolateDamage(_ ordinals: Set<Int>) throws {
    guard hasLocalAudio, !ordinals.isEmpty else { throw ReaderError.invalidResponse }
    var plan =
      try selection
      ?? DownloadSelection(
        Set(1...manifest.files.count),
        ready: Set(1...manifest.files.count),
        manifest: manifest
      )
    guard ordinals.isSubset(of: plan.ready) else { throw ReaderError.invalidResponse }
    let bytes = try DownloadSelection.size(ordinals, in: manifest)
    guard downloaded >= bytes else { throw ReaderError.invalidResponse }
    plan.ready.subtract(ordinals)
    downloaded -= bytes
    selection = plan
    damagedTracks = (damagedTracks ?? []).union(ordinals)
    status = .damaged
    transferId = nil
  }

  mutating func finishTransfer() {
    damagedTracks = nil
    transferId = nil
    downloaded = targetBytes
    if let parts = selection {
      if parts.requested.count == manifest.files.count {
        selection = nil
      } else {
        selection?.ready = parts.requested
      }
    }
    status = .ready
  }

  /// Map an implicit resume to a completed file, keeping the original book
  /// clock. The final millisecond of a single episode is the end marker.
  func selectedResume(_ point: Position?) throws -> Position {
    guard let selection, let first = selection.ready.min() else { throw ReaderError.missingTrack }
    let layout = manifest.timeline
    if let point, layout.contains(point), point.bookMs < layout.durationMs {
      let track = layout.track(at: point.bookMs)
      if includes(track) {
        if point.bookMs + 1 < track.endMs { return point }
        if let next = selection.ready.filter({ $0 > track.ordinal }).min() {
          return layout.position(at: layout.tracks[next - 1].offsetMs)
        }
      }
    }
    return layout.position(at: layout.tracks[first - 1].offsetMs)
  }

  /// A local chapter, history entry or bookmark can start in the middle of
  /// a file. Never substitute another track for an explicit position.
  func selectedQueue(_ request: PlayRequest, local: LocalResume?) throws -> SavedPlaybackQueue {
    try authorize()
    guard let selection, !selection.ready.isEmpty, request.itemId == book.id, request.download == id,
      request.selection == nil
    else { throw ReaderError.unavailable }
    let layout = manifest.timeline
    let cursor: Position
    if let point = request.position {
      guard layout.contains(point), point.bookMs < layout.durationMs, includes(layout.track(at: point.bookMs))
      else { throw ReaderError.missingTrack }
      cursor = point
    } else {
      cursor = try selectedResume(local?.position)
    }
    let entries = layout.tracks.compactMap { track -> PlayRequest? in
      guard selection.ready.contains(track.ordinal) else { return nil }
      return PlayRequest(book.id, title: book.title, selection: TrackSelection(version: id, track: track), download: id)
    }
    guard let index = entries.firstIndex(where: { $0.selection?.track.id == cursor.trackId }) else {
      throw ReaderError.missingTrack
    }
    return SavedPlaybackQueue(
      entries[index],
      following: Array(entries.dropFirst(index + 1)),
      cursor: cursor,
      preceding: Array(entries.prefix(index))
    )
  }
}

extension DownloadManifest {
  // Clients call this only for a validated one-file-per-track manifest.
  var trackSizes: [ReaderID: Int64] {
    Dictionary(uniqueKeysWithValues: zip(timeline.tracks, files).map { ($0.id, $1.lengthBytes) })
  }
}

struct LocalTracks: Equatable, Sendable {
  let version: ReaderID
  // nil means a completed whole-book download. A missing or expired
  // download has no LocalTracks value, not an unlimited set of files.
  let available: Set<Int>?
}

extension Downloads {
  func localTracks(in book: BookDetail) -> LocalTracks? {
    guard allowed, let version = book.mediaVersionId, let timeline = book.timeline,
      version == timeline.mediaVersionId, let copy = books[version], copy.book.id == book.id,
      copy.valid, book.permissions.download, book.canPlay
    else { return nil }
    return LocalTracks(version: version, available: copy.selection?.ready)
  }

  func hasPosition(_ point: Position, item: ReaderID) -> Bool {
    guard allowed, let copy = books[point.mediaVersionId], copy.book.id == item, copy.valid else { return false }
    let layout = copy.manifest.timeline
    return layout.contains(point) && point.bookMs < layout.durationMs && copy.includes(layout.track(at: point.bookMs))
  }

  func hasChapter(_ chapter: Chapter, in book: BookDetail) -> Bool {
    guard allowed, let timeline = book.timeline, let copy = books[timeline.mediaVersionId],
      copy.book.id == book.id, copy.valid
    else { return false }
    return copy.includes(timeline.track(at: chapter.startMs))
  }
}

extension Downloads {
  /// When adding a partial local album explicitly, include only files
  /// already available and keep the original order, independent of cursor.
  func queueEntries(for request: PlayRequest) throws -> [PlayRequest] {
    guard let version = request.download else {
      guard connected else { throw ReaderError.network }
      return [request]
    }
    guard allowed, let copy = books[version], copy.book.id == request.itemId else {
      throw ReaderError.downloadDenied
    }
    try copy.authorize()
    if copy.covers(request) { return [request] }
    guard request.selection == nil, request.position == nil else { throw ReaderError.missingTrack }
    let list = try copy.selectedQueue(request, local: nil)
    return [list.current.inSequence] + list.following
  }
}

/// A small crash-recovery marker is enough because each transfer rechecks
/// old completed tracks first and then promotes missing ordinals in order.
/// Never reuse a marker after a new selection or a fresh registration.
struct DownloadCheckpoint: Codable, Sendable {
  let transfer: ReaderID
  let through: Int
  let bytes: Int64
}

extension OfflineBook {
  var checkpointFile: String { id.description + ".download-cursor.json" }

  mutating func promote(_ ordinal: Int, bytes: Int64) throws {
    guard status == .incomplete, ordinal >= 1, ordinal <= manifest.files.count,
      bytes >= 0, bytes <= targetBytes
    else { throw ReaderError.invalidResponse }
    if selection == nil {
      selection = try DownloadSelection(Set(1...manifest.files.count), manifest: manifest)
    }
    guard selection?.requested.contains(ordinal) == true else { throw ReaderError.invalidResponse }
    selection?.ready.insert(ordinal)
    downloaded = max(downloaded, bytes)
  }

  mutating func restore(_ checkpoint: DownloadCheckpoint) throws {
    guard status == .incomplete, let transferId, !transferId.isEmpty, checkpoint.transfer == transferId else { return }
    // A later full write already includes this file. It may be a sparse
    // selection, so its unrelated gaps cannot be filled by this marker.
    guard selection?.ready.contains(checkpoint.through) != true else { return }
    var restored = self
    try restored.promote(checkpoint.through, bytes: checkpoint.bytes)
    guard var parts = restored.selection else { throw ReaderError.invalidResponse }
    parts.ready.formUnion(parts.requested.filter { $0 <= checkpoint.through })
    guard try DownloadSelection.size(parts.ready, in: manifest) == checkpoint.bytes else {
      throw ReaderError.invalidResponse
    }
    restored.selection = parts
    self = restored
  }
}
