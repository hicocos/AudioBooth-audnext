import Foundation

struct TrackSelection: Codable, Hashable, Sendable {
  let version: ReaderID
  let track: Track

  func checked(in timeline: Timeline) throws -> Track {
    guard track.ordinal > 0 else { throw ReaderError.invalidResponse }
    let index = track.ordinal - 1
    guard version == timeline.mediaVersionId, timeline.tracks.indices.contains(index),
      timeline.tracks[index].id == track.id, timeline.tracks[index].offsetMs == track.offsetMs,
      timeline.tracks[index].durationMs == track.durationMs
    else { throw ReaderError.server(409, "MEDIA_VERSION_CHANGED") }
    return timeline.tracks[index]
  }
}

struct FavoriteTracks: Decodable, Sendable {
  let mediaVersionId: ReaderID?
  let trackIds: [ReaderID]
}

struct FavoriteTrack: Decodable, Identifiable, Sendable {
  let item: BookSummary
  let track: Track
  let playable: Bool
  let mediaVersionId: ReaderID
  var id: ReaderID { track.id }
  var selection: TrackSelection? {
    guard playable, !item.id.isEmpty, !mediaVersionId.isEmpty, !track.id.isEmpty,
      item.availability == "available", item.card?.hasAudio != false, !item.title.isEmpty,
      mediaVersionId == item.mediaVersionId, track.ordinal > 0, track.durationMs > 0, track.offsetMs >= 0,
      track.offsetMs <= 9_007_199_254_740_991 - track.durationMs,
      track.offsetMs + track.durationMs <= (item.durationMs ?? 9_007_199_254_740_991)
    else { return nil }
    return TrackSelection(version: mediaVersionId, track: track)
  }
}

struct CollectionMember: Codable, Hashable, Sendable {
  let itemId: ReaderID
  let trackId: ReaderID?

  init(_ item: ReaderID, track: ReaderID? = nil) {
    itemId = item
    trackId = track
  }
}

struct CollectionEntry: Decodable, Identifiable, Sendable {
  let itemId: ReaderID
  let title: String
  let sourceTrackId: ReaderID?
  let track: Track?
  let mediaVersionId: ReaderID?
  let trackCurrent: Bool?
  let preview: PreviewInfo?

  // The original track ID is the stable edit key. Playback must use the
  // server's newly mapped track ID when a publisher appends an episode.
  var id: CollectionMember { CollectionMember(itemId, track: sourceTrackId) }
  var selection: TrackSelection? {
    guard sourceTrackId != nil, trackCurrent == true, let mediaVersionId, let track else { return nil }
    return TrackSelection(version: mediaVersionId, track: track)
  }
  var playable: Bool {
    preview?.playable != false && (sourceTrackId == nil ? track == nil : selection != nil)
  }
}

struct BookCollection: Decodable, Identifiable, Sendable {
  let collectionId: ReaderID
  let revision: Int64
  let name: String?
  let items: [CollectionEntry]
  var id: ReaderID { collectionId }
  var title: String { name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
}

extension ReaderAPI {
  func favoriteTracks(item: ReaderID) async throws -> FavoriteTracks {
    try await get("me/track-favorites/\(item)")
  }

  func trackFavorites(item: ReaderID? = nil, cursor: String? = nil, limit: Int = 24) async throws -> Page<FavoriteTrack>
  {
    var query = [String: String]()
    query["item_id"] = item?.description
    return try await page("me/track-favorites", query: query, cursor: cursor, limit: limit)
  }

  func setTrackFavorite(_ favorite: Bool, item: ReaderID, track: ReaderID) async throws {
    try await perform(Request(favorite ? .put : .delete, "me/track-favorites/\(item)/\(track)", status: 204))
  }

  func collections(tracks: Bool) async throws -> [BookCollection] {
    var query = ["preview": "true"]
    if tracks {
      query["include_tracks"] = "true"
      query["named_only"] = "true"
    }
    let page: Page<BookCollection> = try await get("me/collections", query: query)
    return page.items.filter { !$0.id.isEmpty && !$0.title.isEmpty }
  }

  /// Send just the changed entries. A partial or permission-filtered view
  /// must never replace the whole list.
  @discardableResult
  func editCollection(
    _ collection: BookCollection?,
    title: String,
    tracks: Bool,
    removing: [CollectionMember] = [],
    adding: [CollectionMember] = []
  ) async throws -> CollectionReceipt {
    struct Change: Encodable {
      let expectedRevision: Int64
      let name: String
      let baseEntries: [CollectionMember]?
      let entries: [CollectionMember]?
      let baseItemIds: [ReaderID]?
      let itemIds: [ReaderID]?
    }
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...100).contains(name.count) else { throw ReaderError.explanation("书单名称需为 1 至 100 个字。") }
    guard tracks || (removing + adding).allSatisfy({ $0.trackId == nil }) else {
      throw ReaderError.explanation("当前站点不支持书单选集。")
    }
    let id = collection?.id ?? ReaderID()
    let update = Change(
      expectedRevision: collection?.revision ?? 0,
      name: name,
      baseEntries: tracks ? removing : nil,
      entries: tracks ? adding : nil,
      baseItemIds: tracks ? nil : removing.map(\.itemId),
      itemIds: tracks ? nil : adding.map(\.itemId)
    )
    let result: CollectionReceipt = try await idempotent(
      Request(.put, "me/collections/\(id)", body: Wire.encode(update), key: ReaderID())
    )
    guard result.collectionId == id, result.revision >= update.expectedRevision else {
      throw ReaderError.invalidResponse
    }
    return result
  }

  func deleteCollection(_ collection: BookCollection, tracks: Bool) async throws {
    var query = ["expected_revision": String(collection.revision)]
    if tracks { query["include_tracks"] = "true" }
    try await perform(Request(.delete, "me/collections/\(collection.id)", query: query, status: 204))
  }
}
