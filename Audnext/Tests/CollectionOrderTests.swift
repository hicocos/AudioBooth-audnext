import Foundation
import Testing

@testable import AudnextCore

private func commute(_ length: Int = 500) -> BookCollection {
  let item = ReaderID()
  let version = ReaderID()
  func album(_ book: ReaderID) -> CollectionEntry {
    CollectionEntry(
      itemId: book,
      title: "整本",
      sourceTrackId: nil,
      track: nil,
      mediaVersionId: nil,
      trackCurrent: nil,
      preview: nil
    )
  }
  let episodes = (1...length).map { n in
    // The current edition has different track IDs from the saved edition.
    let track = Track(trackId: ReaderID(), ordinal: n, offsetMs: Int64(n - 1) * 60_000, durationMs: 60_000, label: nil)
    return CollectionEntry(
      itemId: item,
      title: "选集",
      sourceTrackId: ReaderID(),
      track: track,
      mediaVersionId: version,
      trackCurrent: n != 1,
      preview: nil
    )
  }
  return BookCollection(
    collectionId: ReaderID(),
    revision: 7,
    name: "早班车",
    items: episodes + [album(item), album(ReaderID()), album(ReaderID())]
  )
}

private struct ListEdit: Decodable {
  let name: String
  let expectedRevision: Int64
  let entries: [CollectionMember]?
  let baseEntries: [CollectionMember]?
  let groupMoves: [CollectionOrder.Move]?
  let itemIds: [ReaderID]?
  let baseItemIds: [ReaderID]?
}

private func checkEdits(_ list: BookCollection, conflict: Int? = nil) -> Stub {
  Stub { req, n in
    #expect(req.url?.path == "/api/v1/me/collections/\(list.id)" && req.httpMethod == "PUT")
    let data = try #require(req.httpBody)
    let edit = try Wire.decode(ListEdit.self, from: data)
    #expect(edit.expectedRevision == list.revision + Int64(n - 1))
    #expect(edit.name == list.title && req.value(forHTTPHeaderField: "Idempotency-Key") != nil)
    if n == conflict { return Response(409, data: Data(#"{"code":"REVISION_MISMATCH"}"#.utf8)) }
    return Response(
      200,
      data: Data(
        """
        {"collection_id":"\(list.id)","revision":\(list.revision+Int64(n))}
        """.utf8
      )
    )
  }
}

@Test func adjacentSwapUsesTwoSourceHeadsRegardlessOfEpisodeCount() async throws {
  let list = commute(4_000)
  let stub = checkEdits(list)
  let api = try Fixture.client(stub)
  let changed = try await api.reorderCollection(list, moving: [0], to: 2, tracks: true, groupMoves: true)
  let sent = await stub.all()
  try #require(changed && sent.count == 1)
  let data = try #require(sent.first?.httpBody)
  let edit = try Wire.decode(ListEdit.self, from: data)
  #expect(data.count < 700 && edit.groupMoves == nil && edit.itemIds == nil)
  #expect(edit.baseEntries == [list.items[0].id, list.items[4000].id])
  #expect(edit.entries == [list.items[4000].id, list.items[0].id])
}

@Test func groupMovePreservesHiddenSlotsAndSourceTrackIDsInBothDirections() async throws {
  let list = commute()
  for (start, end, anchor, after) in [(0, 4, 502, true), (3, 0, 0, false), (0, 3, 502, false)] {
    let stub = checkEdits(list)
    let api = try Fixture.client(stub)
    _ = try await api.reorderCollection(list, moving: IndexSet(integer: start), to: end, tracks: true, groupMoves: true)
    let sent = await stub.all()
    try #require(sent.count == 1)
    let data = try #require(sent.first?.httpBody)
    let edit = try Wire.decode(ListEdit.self, from: data)
    #expect(
      data.count < 450 && edit.entries == nil && edit.itemIds == nil && edit.baseEntries == nil
        && edit.baseItemIds == nil
    )
    let key = list.groups[start].entries[0].id
    #expect(edit.groupMoves == [.init(entry: key, anchor: list.items[anchor].id, after: after)])
  }
}

@Test func legacyLargeMoveChecksEveryReceiptAndStopsOnAConflict() async throws {
  let list = commute()
  let heads = list.groups.map { $0.entries[0].id }
  let stub = checkEdits(list)
  let api = try Fixture.client(stub)
  _ = try await api.reorderCollection(list, moving: [0], to: 4, tracks: true, groupMoves: false)
  let requests = await stub.all()
  try #require(requests.count == 3)
  for (i, req) in requests.enumerated() {
    let edit = try Wire.decode(ListEdit.self, from: #require(req.httpBody))
    #expect(edit.baseEntries == [heads[0], heads[i + 1]] && edit.entries == [heads[i + 1], heads[0]])
    #expect(edit.groupMoves == nil)
  }
  #expect(Set(requests.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }).count == 3)
  let conflict = checkEdits(list, conflict: 2)
  let older = try Fixture.client(conflict)
  await #expect(throws: ReaderError.server(409, "REVISION_MISMATCH")) {
    try await older.reorderCollection(list, moving: [3], to: 0, tracks: true, groupMoves: false)
  }
  #expect(await conflict.all().count == 2)
}

@Test func everyDragAppliesTheDisplayedGroupOrderAndLeavesOtherEntriesIntact() throws {
  let list = commute(3)
  let keys = list.groups.map { $0.entries[0].id }
  for mask in 1...15 {
    let source = IndexSet((0..<4).filter { (mask & (1 << $0)) != 0 })
    for to in 0...4 {
      let moved = source.map { keys[$0] }
      let left = (0..<to).filter { !source.contains($0) }.map { keys[$0] }
      let right = (to..<4).filter { !source.contains($0) }.map { keys[$0] }
      let expected = left + moved + right
      let order = try CollectionOrder(list, moving: source, to: to)
      if expected == keys { #expect(order == nil); continue }
      let edit = try #require(order)
      var simulated = keys
      for change in edit.moves {
        let index = try #require(simulated.firstIndex(of: change.entry))
        simulated.remove(at: index)
        let anchor = try #require(simulated.firstIndex(of: change.anchor))
        simulated.insert(change.entry, at: anchor + (change.after ? 1 : 0))
      }
      #expect(simulated == expected && simulated == edit.desired)
    }
  }
  #expect(throws: ReaderError.invalidResponse) { try CollectionOrder(list, moving: [4], to: 1) }
}

@Test func smallLegacyDragLeavesUnchangedBooksOutOfThePayload() async throws {
  let list = commute(1)
  let stub = checkEdits(list)
  let api = try Fixture.client(stub)
  let unchanged = try await api.reorderCollection(list, moving: [1], to: 2, tracks: true, groupMoves: false)
  #expect(!unchanged)
  _ = try await api.reorderCollection(list, moving: [1], to: 4, tracks: true, groupMoves: false)
  let sent = await stub.all()
  try #require(sent.count == 1)
  let edit = try Wire.decode(ListEdit.self, from: #require(sent.first?.httpBody))
  #expect(edit.baseEntries == Array(list.items.dropFirst().map(\.id)))
  #expect(edit.entries == [list.items[2].id, list.items[3].id, list.items[1].id])
}
