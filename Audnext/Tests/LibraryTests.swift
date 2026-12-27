import Foundation
import Testing

@testable import AudnextCore

@Test func sharedBookRoundTripAndEditionCheck() throws {
  let edition = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let point = timeline.position(at: 75_500)
  let link = BookLink(origin: Fixture.origin, item: edition.item, point: point)
  let text = try #require(link.address?.absoluteString)
  #expect(text == "\(Fixture.origin.value)/app/#/reader/book/\(edition.item)?at_ms=75500&version=\(edition.version)")
  #expect(BookLink("海岸\n" + text)?.point(in: timeline) == point)
  #expect(
    BookLink(text.replacingOccurrences(of: edition.version.description, with: ReaderID().description))?.point(
      in: timeline
    ) == nil
  )
  for bad in [
    text + "&at_ms=45", text + "&key=x", text + "\n" + text,
    text.replacingOccurrences(of: "/app/", with: "/api/"),
    text.replacingOccurrences(of: "https://", with: "https://someone@"),
    text.replacingOccurrences(of: "https://", with: "http://"),
    text.replacingOccurrences(of: "75500", with: "-2"),
  ] {
    #expect(BookLink(bad) == nil)
  }
}

@Test func longSelectionsUseAcknowledgedRevision() async throws {
  struct Update: Decodable {
    let expectedRevision: Int64
    let baseEntries: [CollectionMember]
    let entries: [CollectionMember]
  }
  let id = ReaderID()
  let book = ReaderID()
  let members = (0..<407).map { _ in CollectionMember(book, track: ReaderID()) }
  let stub = Stub { request, count in
    #expect(request.httpMethod == "PUT")
    #expect(request.url?.path.hasSuffix(id.description) == true)
    let change: Update = try Wire.decode(from: #require(request.httpBody))
    #expect(change.expectedRevision == Int64(4 + count))
    #expect(change.baseEntries.isEmpty)
    #expect(change.entries == (count == 1 ? Array(members.prefix(384)) : Array(members.suffix(23))))
    return Response(
      200,
      data: Data(
        """
        {"collection_id":"\(id)","revision":\(5 + count)}
        """.utf8
      )
    )
  }
  let api = try Fixture.client(stub)
  let list = BookCollection(collectionId: id, revision: 5, name: "通勤", items: [])
  let count = try await api.appendToCollection(list, title: list.title, tracks: true, members: members + members)
  #expect(count == 407)
  let sent = await stub.all()
  #expect(sent.count == 2)
  #expect(
    sent.first?.value(forHTTPHeaderField: "Idempotency-Key") != sent.last?.value(forHTTPHeaderField: "Idempotency-Key")
  )
}

@Test func favoritePlaybackContinuesThroughInvalidPage() async throws {
  let edition = Edition()
  let stub = Stub { request, count in
    let first = count == 1
    #expect(request.url?.query?.contains("item_id=\(edition.item)") == true)
    #expect(request.url?.query?.contains("cursor=second") == !first)
    let track = first ? edition.first : edition.second
    let body = """
      {"items":[{"item":{"item_id":"\(edition.item)","title":"海岸","availability":"available","media_version_id":"\(edition.version)"},
      "media_version_id":"\(edition.version)","playable":\(!first),
      "track":{"track_id":"\(track)","ordinal":\(count),"offset_ms":\(first ? 0 : 60000),"duration_ms":\(first ? 60000 : 90000)}}],
      "next_cursor":\(first ? "\"second\"" : "null")}
      """
    return Response(200, data: Data(body.utf8))
  }
  let api = try Fixture.client(stub)
  let requests = try await api.allFavoriteRequests(album: edition.item)
  #expect(requests.count == 1)
  #expect(requests.first?.selection?.track.id == edition.second)
}
