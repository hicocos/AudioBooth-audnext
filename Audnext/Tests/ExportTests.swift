import Foundation
import Testing

@testable import AudnextCore

private let job = ReaderID()
private let nextJob = ReaderID()
private let export = RecordExport(
  state: .ready,
  exportId: job,
  expiresAt: Date(timeIntervalSinceNow: 10_000),
  pageNumber: 3,
  hasMore: true,
  error: nil
)
private let archive = """
    {"format_version":1,"user_id":"\(Fixture.user)","page_number":3,"has_more":true,
    "progress":[{"chapter":10}],"bookmarks":[{"note":"笔记 \\" :{}[]\\\\ \\n 第一天"}],"history":[{"entry":{"details":[{}]}},{}]}
  """

@Test func exportJobAndVolumeUseOnlyAuthenticatedLocalPathsAndOriginalBytes() async throws {
  let bytes = Data(archive.utf8)
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    #expect(request.url?.host == "books.example.org" && request.value(forHTTPHeaderField: "Cookie") != nil)
    if request.httpMethod == "POST" {
      #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value && request.httpBody == nil)
      if path.hasSuffix("/next") { #expect(path == "/api/v1/me/export/\(job)/next") }
      let id = path.hasSuffix("/next") ? nextJob : job
      return Response(202, data: Data("{\"export_id\":\"\(id)\"}".utf8))
    }
    if path == "/api/v1/me/export" {
      let status = """
          {"state":"ready","page_number":3,"export_id":"\(job)","error":null,"has_more":true,"expires_at":"2099-01-01T00:00:00Z"}
        """
      return Response(200, data: Data(status.utf8))
    }
    #expect(path == "/api/v1/me/export/\(job)")
    return Response(200, data: bytes, mimeType: "application/json")
  }
  let api = try Fixture.client(stub)
  #expect(try await api.queueExport() == job)
  let status = try await api.recordExport()
  let volume = try await api.volume(for: status)
  #expect(volume.owner == api.identity && volume.id == job && volume.page == 3)
  #expect(volume.progress == 1 && volume.bookmarks == 1 && volume.history == 2 && volume.data == bytes)
  #expect(try await api.queueExport(after: status) == nextJob)
  #expect(await stub.all().count == 4)
}

@Test func exportRefusesAmbiguousStaleOversizeAndForeignRecords() throws {
  let owner = ReaderIdentity(origin: Fixture.origin, userId: Fixture.user, deviceId: Fixture.device)
  for (old, new) in [
    (Fixture.user.description, ReaderID().description),
    (#""page_number":3"#, #""page_number":4"#),
    (#""has_more":true"#, #""has_more":false"#),
    (#""has_more":true"#, #""has_more":true,"has_more":false"#),
    (#""format_version":1"#, #""format_version":1,"extra":"test""#),
    (#""format_version":1"#, #""format_version":2"#),
    (#"{"chapter":10}"#, "5"),
    (#"{"chapter":10}"#, Array(repeating: "{}", count: 2001).joined(separator: ",")),
  ] {
    let changed = Data(archive.replacingOccurrences(of: old, with: new).utf8)
    #expect(throws: ReaderError.self) {
      try RecordVolume(response: Response(200, data: changed, mimeType: "application/json"), for: export, owner: owner)
    }
  }
  let wrong = [
    Response(200, data: Data(archive.utf8), mimeType: "text/html"),
    Response(200, data: Data(count: RecordVolume.maximum + 1), mimeType: "application/json"),
  ]
  for response in wrong {
    #expect(throws: ReaderError.invalidResponse) { try RecordVolume(response: response, for: export, owner: owner) }
  }
  #expect(throws: ReaderError.self) { try export.readyID(now: .distantFuture) }
}

@Test func queuedExpiredAndFinalVolumesCannotRequestSuccessors() async throws {
  let stub = Stub { _, _ in
    Issue.record("Expected no request"); throw ReaderError.network
  }
  let api = try Fixture.client(stub)
  for state: RecordExport.State in [.queued, .ready, .failed, .none] {
    let status = RecordExport(
      state: state,
      exportId: job,
      expiresAt: .distantFuture,
      pageNumber: 1,
      hasMore: false,
      error: nil
    )
    await #expect(throws: ReaderError.self) { try await api.queueExport(after: status) }
  }
  let expired = RecordExport(
    state: .ready,
    exportId: job,
    expiresAt: .distantPast,
    pageNumber: 1,
    hasMore: true,
    error: nil
  )
  await #expect(throws: ReaderError.self) { try await api.volume(for: expired) }
  #expect(await stub.all().isEmpty)
}
