import Foundation

/// A move from the displayed groups is translated against the server's saved
/// order, before local sorting and before remapping tracks for playback.
struct CollectionOrder: Sendable {
  struct Move: Codable, Equatable, Sendable {
    let entry: CollectionMember
    let anchor: CollectionMember
    let after: Bool
  }

  let original: [CollectionMember]
  let desired: [CollectionMember]
  let moves: [Move]
  let groups: [[CollectionMember]]
  let indices: [Int]
  let changed: Range<Int>

  init?(_ list: BookCollection, moving source: IndexSet, to destination: Int) throws {
    var keys: [CollectionGroup.Key: Int] = [:]
    var seen = Set<CollectionMember>()
    var members: [[CollectionMember]] = []
    var heads: [CollectionMember] = []
    for entry in list.items {
      let key = CollectionGroup.Key(book: entry.itemId, episodes: entry.sourceTrackId != nil)
      guard !entry.itemId.isEmpty, entry.sourceTrackId?.isEmpty != true, seen.insert(entry.id).inserted
      else { throw ReaderError.invalidResponse }
      if let index = keys[key] {
        members[index].append(entry.id)
      } else {
        keys[key] = members.count
        members.append([entry.id])
        heads.append(entry.id)
      }
    }
    guard !source.isEmpty, source.allSatisfy(heads.indices.contains), (0...heads.count).contains(destination)
    else { throw ReaderError.invalidResponse }
    let stable = heads.indices.filter { !source.contains($0) }
    let insertion = destination - source.count(in: 0..<destination)
    var order = stable
    order.insert(contentsOf: source, at: insertion)
    guard let first = order.indices.first(where: { order[$0] != $0 }),
      let last = order.indices.last(where: { order[$0] != $0 })
    else { return nil }
    original = heads
    desired = order.map { heads[$0] }
    groups = members
    indices = order
    changed = first..<(last + 1)
    if insertion < stable.count {
      let anchor = heads[stable[insertion]]
      moves = source.map { Move(entry: heads[$0], anchor: anchor, after: false) }
    } else {
      let anchor = heads[stable[insertion - 1]]
      moves = source.reversed().map { Move(entry: heads[$0], anchor: anchor, after: true) }
    }
  }
}

extension ReaderAPI {
  /// Only send non-empty, revision-checked edits. Even a very long album
  /// uses two heads for an adjacent switch or one move for a single drag.
  func reorderCollection(
    _ list: BookCollection,
    moving source: IndexSet,
    to destination: Int,
    tracks: Bool,
    groupMoves: Bool
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard !list.id.isEmpty, !list.title.isEmpty, (1..<9_007_199_254_740_991).contains(list.revision) else {
      throw ReaderError.invalidResponse
    }
    guard let plan = try CollectionOrder(list, moving: source, to: destination) else { return false }
    guard tracks || !plan.original.contains(where: { $0.trackId != nil }) else { throw ReaderError.invalidResponse }
    if plan.changed.count == 2 {
      try await editCollection(
        list,
        title: list.title,
        tracks: tracks,
        removing: Array(plan.original[plan.changed]),
        adding: Array(plan.desired[plan.changed])
      )
      return true
    }
    if groupMoves, plan.moves.count <= 192 {
      struct Change: Encodable {
        let name: String
        let expectedRevision: Int64
        let groupMoves: [CollectionOrder.Move]
      }
      let body = try Wire.encode(Change(name: list.title, expectedRevision: list.revision, groupMoves: plan.moves))
      let receipt: CollectionReceipt = try await idempotent(
        Request(.put, "me/collections/\(list.id)", body: body, key: ReaderID())
      )
      guard receipt.collectionId == list.id && receipt.revision == list.revision + 1 else {
        throw ReaderError.invalidResponse
      }
      return true
    }

    // Old sites understand only visible member edits. Send the changed
    // span if small, otherwise swap adjacent heads with a fresh revision.
    if plan.groups[plan.changed].reduce(0, { $0 + $1.count }) <= 192 {
      try await editCollection(
        list,
        title: list.title,
        tracks: tracks,
        removing: plan.groups[plan.changed].flatMap { $0 },
        adding: plan.indices[plan.changed].flatMap { plan.groups[$0] }
      )
      return true
    }
    var heads = plan.original
    var current = list
    for start in plan.changed {
      guard let index = heads[start...].firstIndex(of: plan.desired[start]) else { throw ReaderError.invalidResponse }
      for high in stride(from: index, to: start, by: -1) {
        try Task.checkCancellation()
        let pair = [heads[high - 1], heads[high]]
        let receipt = try await editCollection(
          current,
          title: list.title,
          tracks: tracks,
          removing: pair,
          adding: Array(pair.reversed())
        )
        guard receipt.revision == current.revision + 1 else { throw ReaderError.invalidResponse }
        heads.swapAt(high - 1, high)
        current = BookCollection(
          collectionId: receipt.collectionId,
          revision: receipt.revision,
          name: list.title,
          items: []
        )
      }
    }
    return true
  }
}
