import Foundation

/// Only the browsed prefix is a concrete queue. Keep the cursor in this
/// signed-in player, never in a long-lived queue file or a different account.
struct FavoriteSource: Sendable {
  enum Check: Sendable { case picked, first }
  var initial: Check?
  var explicit: CollectionMember?
  var approved: FavoriteTracks?
  let album: ReaderID?
  private(set) var next: String?
  var hasMore: Bool { next != nil }
  private var visited: Set<String>
  private var seen = Set<ReaderID>()
  private var covers: [ReaderID: AlbumPreview] = [:]

  init(album: ReaderID?, visited: Set<String> = []) {
    self.album = album
    self.visited = visited
  }

  func preview(for request: PlayRequest) -> AlbumPreview? {
    guard let hint = covers[request.itemId], hint.version == request.selection?.version else { return nil }
    return hint
  }

  mutating func append(_ page: Page<FavoriteTrack>) throws -> [PlayRequest] {
    if let cursor = page.nextCursor {
      guard (1...4096).contains(cursor.utf8.count),
        !cursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, visited.insert(cursor).inserted
      else { throw ReaderError.explanation("收藏列表已变化，请刷新收藏后重试。") }
    }
    next = page.nextCursor
    var requests: [PlayRequest] = []
    for row in page.items {
      guard album == nil || album == row.item.id, let request = row.request, seen.insert(row.track.id).inserted else {
        continue
      }
      if covers[request.itemId]?.version != row.mediaVersionId { covers[request.itemId] = AlbumPreview(row.item) }
      requests.append(request)
    }
    return requests
  }
}

extension FavoriteTrack {
  var request: PlayRequest? {
    guard let selection else { return nil }
    return PlayRequest(item.id, title: item.title, selection: selection)
  }
}

struct FavoriteStart: Sendable {
  let source: FavoriteSource
  let earlier: [PlayRequest]
  let current: PlayRequest
  let following: [PlayRequest]
  let exact: Bool

  static let missing = ReaderError.explanation("这集已移除或音频版本有变化，请刷新收藏后重试。")
  static let empty = ReaderError.explanation("收藏的音频暂时都不可播放。")
}

/// A failed read returns neither partial edits nor a new cursor. The old
/// source remains usable for a retry, even if several pages overlapped.
struct FavoriteResult: Sendable {
  let source: FavoriteSource
  let entries: [PlayRequest]
  let membership: FavoriteTracks?
}

extension ReaderAPI {
  /// Tapping a visible favorite never scans the pages after it. If all
  /// visible entries are stale, "play all" can advance to the first usable page.
  func favoriteStart(
    album: ReaderID?,
    visible: Page<FavoriteTrack>?,
    visited: Set<String> = [],
    selected: CollectionMember? = nil
  ) async throws -> FavoriteStart {
    try Task.checkCancellation()
    var source = FavoriteSource(album: album, visited: visited)
    var entries: [PlayRequest]
    if let visible {
      entries = try source.append(visible)
    } else {
      entries = try source.append(await trackFavorites(item: album, limit: 100))
    }
    let index: Int
    if let selected {
      guard let found = entries.firstIndex(where: { $0.id == selected }) else { throw FavoriteStart.missing }
      index = found
    } else {
      while entries.isEmpty, let cursor = source.next {
        try Task.checkCancellation()
        entries = try source.append(await trackFavorites(item: album, cursor: cursor, limit: 100))
      }
      guard !entries.isEmpty else { throw FavoriteStart.empty }
      index = 0
    }
    try Task.checkCancellation()
    source.initial = selected == nil ? .first : .picked
    source.explicit = selected
    return FavoriteStart(
      source: source,
      earlier: Array(entries.prefix(index)),
      current: entries[index],
      following: Array(entries.dropFirst(index + 1)),
      exact: selected != nil
    )
  }

  /// Recheck membership once per album *per transition*. Never let a stale
  /// selection silently play a different track. Permission failures here
  /// concern membership only and do not revoke unrelated book access.
  func resolveFavorites(
    _ candidates: [PlayRequest],
    source initial: FavoriteSource,
    forward: Bool = true,
    exact: Bool = false
  ) async throws -> FavoriteResult {
    var source = initial
    source.initial = nil
    source.explicit = nil
    source.approved = nil
    var entries = candidates
    var checks: [ReaderID: (FavoriteTracks, Set<ReaderID>)] = [:]
    while true {
      for (index, entry) in entries.enumerated() {
        try Task.checkCancellation()
        guard let selection = entry.selection else { throw ReaderError.invalidResponse }
        if checks[entry.itemId] == nil {
          let membership: FavoriteTracks
          do {
            membership = try await favoriteTracks(item: entry.itemId)
          } catch let error as ReaderError where error.deniesBook {
            membership = FavoriteTracks(mediaVersionId: nil, trackIds: [])
          }
          try Task.checkCancellation()
          checks[entry.itemId] = (membership, Set(membership.trackIds))
        }
        if let (album, tracks) = checks[entry.itemId], album.mediaVersionId == selection.version,
          tracks.contains(selection.track.id)
        {
          source.explicit = exact ? entry.id : nil
          source.approved = album
          return FavoriteResult(source: source, entries: Array(entries.dropFirst(index)), membership: album)
        }
        if exact { throw FavoriteStart.missing }
      }
      if exact { throw FavoriteStart.missing }
      guard forward, let cursor = source.next else {
        return FavoriteResult(source: source, entries: [], membership: nil)
      }
      try Task.checkCancellation()
      let page = try await trackFavorites(item: source.album, cursor: cursor, limit: 100)
      try Task.checkCancellation()
      entries = try source.append(page)
    }
  }
}
