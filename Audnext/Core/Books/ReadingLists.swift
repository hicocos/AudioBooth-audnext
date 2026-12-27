import Foundation

struct CollectionGroup: Identifiable, Sendable {
  struct Key: Hashable, Sendable {
    let book: ReaderID
    let episodes: Bool
  }
  let id: Key
  var entries: [CollectionEntry]
  var title: String { entries.first?.title ?? "" }

  static func ordered(_ entries: [CollectionEntry]) -> [Self] {
    var indices: [Key: Int] = [:]
    var result: [Self] = []
    var seen = Set<CollectionMember>()
    for entry in entries where seen.insert(entry.id).inserted {
      let key = Key(book: entry.itemId, episodes: entry.sourceTrackId != nil)
      if let i = indices[key] {
        result[i].entries.append(entry)
      } else {
        indices[key] = result.count
        result.append(Self(id: key, entries: [entry]))
      }
    }
    for i in result.indices where result[i].id.episodes {
      result[i].entries.sort { ($0.track?.ordinal ?? .max) < ($1.track?.ordinal ?? .max) }
    }
    return result
  }
}

/// Keep the source edit keys separate from playback IDs, which may have
/// been remapped by a newer edition. Starting in the middle preserves both
/// sides of the list and skips unavailable entries in either direction.
struct CollectionPlayback: Sendable {
  let groups: [CollectionGroup]
  let requests: [PlayRequest]
  private let indices: [CollectionMember: Int]

  static func prepare(_ list: BookCollection, offline: Bool) async throws -> Self {
    try Task.checkCancellation()
    let groups = list.groups
    var positions: [CollectionMember: Int] = [:]
    var sequence: [PlayRequest] = []
    var seen: [CollectionMember: Int] = [:]
    for group in groups {
      try Task.checkCancellation()
      for member in group.entries {
        positions[member.id] = sequence.count
        guard member.playable, !offline || member.mediaVersionId != nil else { continue }
        let request = PlayRequest(
          member.itemId,
          title: member.title,
          selection: member.selection,
          download: offline ? member.mediaVersionId : nil
        )
        if let existing = seen[request.id] {
          positions[member.id] = existing
        } else {
          seen[request.id] = sequence.count
          sequence.append(request)
        }
      }
    }
    return Self(groups: groups, requests: sequence, indices: positions)
  }

  func index(for original: CollectionMember) -> Int? {
    guard let index = indices[original], requests.indices.contains(index) else { return nil }
    return index
  }
}

extension BookCollection {
  var groups: [CollectionGroup] { CollectionGroup.ordered(items) }
  var ordered: [CollectionEntry] { groups.flatMap(\.entries) }

  func missing(_ proposed: [CollectionMember]) -> [CollectionMember] {
    var seen = Set<CollectionMember>()
    for entry in items {
      seen.insert(entry.id)
      if let selection = entry.selection { seen.insert(CollectionMember(entry.itemId, track: selection.track.id)) }
    }
    return proposed.filter { seen.insert($0).inserted }
  }
}

struct CollectionReceipt: Decodable, Sendable {
  let collectionId: ReaderID
  let revision: Int64
}

extension ReaderAPI {
  /// Reserve the same list identity and use the returned revision for every
  /// chunk. Server limits apply to each edit, even with very long albums.
  func appendToCollection(
    _ list: BookCollection?,
    title: String,
    tracks: Bool,
    members: [CollectionMember]
  ) async throws -> Int {
    var current = list
    var seen = Set<CollectionMember>()
    let additions = list?.missing(members) ?? members.filter { seen.insert($0).inserted }
    guard !additions.isEmpty || list == nil else { return 0 }
    var sent = 0
    repeat {
      try Task.checkCancellation()
      let chunk = Array(additions.dropFirst(sent).prefix(384))
      do {
        let receipt = try await editCollection(current, title: title, tracks: tracks, adding: chunk)
        current = BookCollection(collectionId: receipt.collectionId, revision: receipt.revision, name: title, items: [])
        sent += chunk.count
      } catch {
        if sent == 0 { throw error }
        throw ReaderError.explanation("已加入 \(sent) 项。请刷新书单，继续添加剩余内容。")
      }
    } while sent < additions.count
    return sent
  }
}

/// A cached reading list is only an order of identifiers. Rebuild titles,
/// playable ranges and offline authority from licensed downloads every time.
struct LocalListOrder: Codable, Sendable {
  struct Member: Codable, Sendable {
    let source: CollectionMember
    let playableTrack: ReaderID?
    let version: ReaderID?
  }
  let id: ReaderID
  let title: String
  let revision: Int64
  let items: [Member]

  init(_ list: BookCollection) {
    id = list.id
    revision = list.revision
    title = list.title
    items = list.ordered.filter(\.playable).map {
      Member(source: $0.id, playableTrack: $0.selection?.track.id, version: $0.selection?.version)
    }
  }

  func licensed(_ downloads: [OfflineBook]) -> BookCollection? {
    let available = Dictionary(grouping: downloads.filter(\.valid), by: { $0.book.id })
    var byVersion: [ReaderID: [ReaderID: Track]] = [:]
    return licensed(available: available, byVersion: &byVersion)
  }

  private func licensed(
    available: [ReaderID: [OfflineBook]],
    byVersion: inout [ReaderID: [ReaderID: Track]]
  ) -> BookCollection? {
    let entries: [CollectionEntry] = items.compactMap { member in
      guard !Task.isCancelled, let matching = available[member.source.itemId] else { return nil }
      let eligible = matching.filter { member.version == nil || $0.id == member.version }
      guard eligible.count == 1, let copy = eligible.first else { return nil }
      var track: Track?
      if let key = member.playableTrack {
        // A long album can be present in several saved playlists. Index
        // its validated track IDs only once across this entire rebuild.
        if byVersion[copy.id] == nil {
          byVersion[copy.id] = Dictionary(uniqueKeysWithValues: copy.manifest.timeline.tracks.map { ($0.id, $0) })
        }
        track = byVersion[copy.id]?[key]
      }
      if member.source.trackId != nil && track == nil { return nil }
      if let track {
        guard copy.includes(track) else { return nil }
      } else if copy.selection != nil {
        return nil
      }
      let preview = PreviewInfo(
        coverUrl: copy.book.cover?.url,
        durationMs: track?.durationMs ?? copy.book.durationMs,
        playable: true,
        versionMatches: true
      )
      return CollectionEntry(
        itemId: copy.book.id,
        title: copy.book.title,
        sourceTrackId: member.source.trackId,
        track: track,
        mediaVersionId: copy.id,
        trackCurrent: track != nil,
        preview: preview
      )
    }
    guard !entries.isEmpty else { return nil }
    return BookCollection(collectionId: id, revision: revision, name: title, items: entries)
  }

  static func rebuild(_ files: DeviceFiles, name: String, copies: [OfflineBook]) async throws -> [BookCollection] {
    let orders: [LocalListOrder] = try files.load(name) ?? []
    let available = Dictionary(grouping: copies.filter(\.valid), by: { $0.book.id })
    var byVersion: [ReaderID: [ReaderID: Track]] = [:]
    var result: [BookCollection] = []
    for order in orders {
      try Task.checkCancellation()
      if let list = order.licensed(available: available, byVersion: &byVersion) { result.append(list) }
    }
    return result
  }

  static func encode(_ values: [BookCollection]) async throws -> Data {
    try Task.checkCancellation()
    return try Wire.encode(values.map(Self.init))
  }
}

@MainActor
final class ReadingLists {
  let api: ReaderAPI
  let files: DeviceFiles
  let downloads: Downloads
  private let file = "reading-lists.json"
  private var serial = 0

  init(api: ReaderAPI, files: DeviceFiles, downloads: Downloads) {
    self.api = api
    self.files = files
    self.downloads = downloads
  }

  func load(online: Bool, tracks: Bool) async throws -> [BookCollection] {
    if online {
      serial += 1
      let token = serial
      do {
        let values = try await api.collections(tracks: tracks)
        try Task.checkCancellation()
        if token == serial, let data = try? await LocalListOrder.encode(values) {
          try Task.checkCancellation()
          if token == serial { try? files.saveEncoded(data, as: file) }
        }
        return values
      } catch {
        if (error as? ReaderError)?.removesPreview == true && token == serial { try? files.remove(file) }
        throw error
      }
    }
    guard downloads.allowed else { return [] }
    let copies = Array(downloads.books.values)
    let result = try await LocalListOrder.rebuild(files, name: file, copies: copies)
    try Task.checkCancellation()
    guard downloads.allowed else { return [] }
    // Rights can change while the local index is being read.
    return result.compactMap { list in
      let selected = list.items.filter { entry in
        guard let id = entry.mediaVersionId, let copy = downloads.books[id], copy.valid else { return false }
        if let track = entry.selection?.track { return copy.includes(track) }
        return copy.selection == nil
      }
      guard !selected.isEmpty else { return nil }
      return BookCollection(collectionId: list.id, revision: list.revision, name: list.name, items: selected)
    }
  }

  func forget(_ id: ReaderID) {
    serial += 1
    guard var orders: [LocalListOrder] = try? files.load(file) else { return }
    orders.removeAll { $0.id == id }
    try? files.save(orders, as: file)
  }
}

struct FavoriteAlbum: Identifiable, Decodable, Sendable {
  let item: BookSummary
  let trackCount: Int
  var id: ReaderID { item.id }
}

extension ReaderAPI {
  func favoriteAlbums(cursor: String? = nil) async throws -> Page<FavoriteAlbum> {
    try await page("me/track-favorites/albums", cursor: cursor)
  }

  func allFavoriteRequests(album: ReaderID?) async throws -> [PlayRequest] {
    var requests: [PlayRequest] = []
    var cursor: String?
    var seen = Set<CollectionMember>()
    var visited = Set<String>()
    repeat {
      try Task.checkCancellation()
      let page = try await trackFavorites(item: album, cursor: cursor, limit: 100)
      for entry in page.items {
        guard album == nil || entry.item.id == album else { throw ReaderError.invalidResponse }
        guard let selection = entry.selection else { continue }
        let request = PlayRequest(entry.item.id, title: entry.item.title, selection: selection)
        if seen.insert(request.id).inserted { requests.append(request) }
      }
      cursor = page.nextCursor
      if let cursor, !visited.insert(cursor).inserted { throw ReaderError.invalidResponse }
    } while cursor != nil
    return requests
  }
}
