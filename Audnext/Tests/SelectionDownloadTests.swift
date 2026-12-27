import Foundation
import Testing

@testable import AudnextCore

@Test @MainActor func sparseDownloadAndResumeFetchOnlyMissingFiles() async throws {
  let edition = Edition()
  let source = try authorizedBook(edition)
  let layout = source.manifest.timeline
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { request, count in
    let path = request.url?.path ?? ""
    if request.httpMethod == "DELETE" { return Response(204) }
    if path.hasSuffix("/download") { return Response(200, data: try Wire.encode(source.manifest)) }
    if path.hasSuffix("/\(source.book.id)") { return Response(200, data: try Wire.encode(source.book)) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    guard let index = source.manifest.files.firstIndex(where: { $0.url == path }) else { return Response(404) }
    if index == 0 && count == 1 { for await _ in gate.stream { break } }
    let file = source.manifest.files[index]
    return Response(206, data: Data([UInt8(index + 1)]), etag: file.etag, contentRange: "bytes 0-0/1")
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  func open() throws -> Downloads { try Downloads(api: api, files: files, sessions: sessions, progress: progress) }
  func waitForQueue(_ manager: Downloads) async throws {
    for _ in 0..<500 {
      if manager.active == nil && manager.waiting.isEmpty { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Download worker did not finish")
  }
  let manager = try open()
  try await manager.enqueue(source.book, tracks: [edition.second])
  try await waitForQueue(manager)
  let copy = try #require(manager.books[edition.version])
  #expect(copy.status == .ready && copy.valid && copy.selection?.ready == [2])
  #expect(copy.downloaded == 1 && copy.targetBytes == 1 && copy.total == 2 && copy.canExtend)
  #expect(await stub.count(source.manifest.files[0].url) == 0)
  #expect(await stub.count(source.manifest.files[1].url) == 1)
  await #expect(throws: ReaderError.missingTrack) {
    try await manager.file(edition.version, track: layout.tracks[0])
  }
  #expect(manager.books[edition.version]?.valid == true)
  try await manager.enqueue(source.book, tracks: [edition.first])
  for _ in 0..<500 {
    if await stub.count(source.manifest.files[0].url) > 0 { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(manager.active == edition.version)
  manager.pause(edition.version)
  gate.continuation.finish()
  await manager.shutdown()
  let offline = try open()
  offline.connectivity(false, permitsDownloads: true)
  progress.connected = false
  let interrupted = try #require(offline.books[edition.version])
  #expect(interrupted.selection?.ready == [2] && interrupted.status == .incomplete && interrupted.valid)
  #expect(offline.waiting.isEmpty && interrupted.targetBytes == 2)
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: offline)
  player.networkAvailable = false
  player.restoreQueue(from: files)
  let entry = PlayRequest(edition.item, title: "海岸", download: edition.version)
  player.play(entry)
  await player.operation?.value
  #expect(player.current?.selection?.track.id == edition.second)
  #expect(player.range == 60_000...150_000 && player.positionMs == 60_000 && output.mediaMs == 0)
  output.tick(3_987)
  player.pause()
  #expect(offline.positions[edition.version]?.position.bookMs == 63_987)
  await player.shutDown()
  let coldEntry = try interrupted.selectedQueue(entry, local: offline.positions[edition.version])
  #expect(coldEntry.current.position?.bookMs == 63_987)
  await offline.shutdown()
  let resumed = try open()
  resumed.connectivity(true, permitsDownloads: true)
  resumed.resume(edition.version)
  try await waitForQueue(resumed)
  let finished = try #require(resumed.books[edition.version])
  #expect(finished.valid && finished.selection == nil && finished.downloaded == finished.total)
  #expect(await stub.count(source.manifest.files[0].url) == 2)
  #expect(await stub.count(source.manifest.files[1].url) == 1)
  #expect(resumed.positions[edition.version]?.position.bookMs == 63_987)
  _ = try await resumed.file(edition.version, track: layout.tracks[0])
  try finished.validate(device: api.identity.deviceId)
  await resumed.shutdown()
}

@Test func selectedAudioNeverSubstitutesTracksForExplicitPositions() throws {
  let edition = Edition()
  let original = try authorizedBook(edition)
  var copy = original
  copy.selection = try DownloadSelection([2], ready: [2], manifest: copy.manifest)
  copy.downloaded = 1
  try copy.validate(device: Fixture.device)
  let request = PlayRequest(edition.item, title: "海岸", download: copy.id)
  let layout = copy.manifest.timeline
  #expect(!copy.covers(request))
  #expect(throws: ReaderError.missingTrack) {
    try copy.selectedQueue(request.resuming(layout.position(at: 3400)), local: nil)
  }
  let queue = try copy.selectedQueue(request.resuming(layout.position(at: 62_999)), local: nil)
  #expect(queue.current.selection?.track.id == edition.second)
  #expect(queue.current.position?.bookMs == 62_999)
  #expect(queue.following.isEmpty && queue.preceding == nil)
  #expect(throws: ReaderError.mediaChanged) { try copy.choose([ReaderID()]) }
  #expect(throws: ReaderError.invalidResponse) { try DownloadSelection([0], manifest: copy.manifest) }
  #expect(throws: ReaderError.invalidResponse) { try DownloadSelection([1], ready: [2], manifest: copy.manifest) }
  copy.selection?.ready = [1]
  #expect(throws: ReaderError.invalidResponse) { try copy.validate(device: Fixture.device) }
  var upgraded = try Wire.decode(OfflineBook.self, from: Wire.encode(original))
  try upgraded.validate(device: Fixture.device)
  #expect(upgraded.selection == nil && upgraded.targetBytes == 2)
  upgraded.status = .revoked
  #expect(!upgraded.valid)
}

@Test func verifiedAudioIsReusedOnlyWhileAnUnchangedFileIsPresent() async throws {
  let copy = try authorizedBook(Edition())
  let stub = Stub { request, _ in
    let index = try #require(copy.manifest.files.firstIndex { $0.url == request.url?.path })
    let file = copy.manifest.files[index]
    return Response(206, data: Data([UInt8(index + 1)]), etag: file.etag, contentRange: "bytes 0-0/1")
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer { try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent()) }
  let storage = AudioFiles(files)
  try await storage.transfer(copy.manifest, api: api) { _ in }
  let file = copy.manifest.files[0]
  let url = try await storage.verifiedURL(file, version: copy.id)
  for _ in 0..<25 { #expect(try await storage.verifiedURL(file, version: copy.id) == url) }
  #expect(await storage.verificationReads == 1)
  _ = try await storage.verifiedURL(file, version: copy.id, force: true)
  #expect(await storage.verificationReads == 2)
  let time = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
  try await Task.sleep(for: .milliseconds(20))
  try Data([42]).write(to: url)
  try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
  await #expect(throws: ReaderError.damagedAudio) { try await storage.verifiedURL(file, version: copy.id) }
  try Data([1]).write(to: url, options: .atomic)
  _ = try await storage.verifiedURL(file, version: copy.id)
  #expect(await storage.verificationReads == 4)
  try await storage.remove(copy.id)
  await #expect(throws: ReaderError.damagedAudio) { try await storage.verifiedURL(file, version: copy.id) }
}
