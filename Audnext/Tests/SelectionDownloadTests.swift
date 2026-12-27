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
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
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

@Test @MainActor func offlineInspectionChecksCompletedTracksOnlyAndRepairRefetchesOnlyDamage() async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if request.httpMethod == "DELETE" { return Response(204) }
    if path.hasSuffix("/download") { return Response(200, data: try Wire.encode(copy.manifest)) }
    if path.hasSuffix("/\(copy.book.id)") { return Response(200, data: try Wire.encode(copy.book)) }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    guard let index = copy.manifest.files.firstIndex(where: { $0.url == path }) else { return Response(404) }
    return Response(
      206,
      data: Data([UInt8(index + 1)]),
      etag: copy.manifest.files[index].etag,
      contentRange: "bytes 0-0/1"
    )
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  try files.save(copy, as: copy.file)
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  let player = ReaderPlayer(
    api: api,
    sessions: sessions,
    progress: progress,
    output: OutputStub(),
    downloads: downloads
  )
  try await downloads.audio.transfer(copy.manifest, api: api) { _ in }
  downloads.connectivity(false, permitsDownloads: true)
  let first = copy.manifest.files[0]
  let last = copy.manifest.files[1]
  let url = try await downloads.audio.verifiedURL(last, version: copy.id)
  let result = DownloadBatch()
  await result.run(.inspect, copies: downloads.ordered, downloads: downloads, player: player)
  #expect(result.handled == 1 && result.succeeded == 1 && result.issues.isEmpty && result.inspected == 2)
  #expect(await downloads.audio.verificationReads == 3)
  #expect(await stub.all().count == 2)
  try Data([88]).write(to: url)
  await #expect(throws: CancellationError.self) {
    try await downloads.inspect(copy.id) { done, count in
      #expect(count == 2)
      if done == 1 { throw CancellationError() }
    }
  }
  #expect(downloads.books[copy.id]?.valid == true && downloads.busy.isEmpty)
  player.current = PlayRequest(copy.book.id, title: "海岸", download: copy.id)
  let skipped = DownloadBatch()
  await skipped.run(.inspect, copies: downloads.ordered, downloads: downloads, player: player)
  #expect(skipped.issues.count == 1 && downloads.books[copy.id]?.valid == true)
  player.current = nil
  let broken = DownloadBatch()
  await broken.run(.inspect, copies: downloads.ordered, downloads: downloads, player: player)
  #expect(broken.handled == 1 && broken.succeeded == 0 && broken.issues.count == 1)
  #expect(downloads.books[copy.id]?.status == .damaged && downloads.busy.isEmpty)
  let saved: OfflineBook? = try files.load(copy.file)
  #expect(saved?.status == .damaged)
  #expect(await stub.all().count == 2)
  downloads.connectivity(true, permitsDownloads: true)
  downloads.resumeAll()
  for _ in 0..<500 {
    if downloads.active == nil { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(downloads.books[copy.id]?.valid == true)
  #expect(await stub.count(first.url) == 1)
  #expect(await stub.count(last.url) == 2)
  #expect(try Data(contentsOf: url) == Data([2]))
  await player.shutDown()
  await downloads.shutdown()
}

@Test @MainActor func offlineInspectionHonorsRevocationAndLeavesUnselectedFilesAlone() async throws {
  let edition = Edition()
  var copy = try authorizedBook(edition)
  copy.selection = try DownloadSelection([1, 2], ready: [2], manifest: copy.manifest)
  copy.status = .incomplete
  copy.downloaded = 1
  let file = copy.manifest.files[1]
  let stub = Stub { request, _ in
    #expect(request.url?.path == file.url)
    return Response(206, data: Data([2]), etag: file.etag, contentRange: "bytes 0-0/1")
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  try files.save(copy, as: copy.file)
  let manager = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  try await manager.audio.transfer(copy.manifest, api: api, selection: DownloadSelection([2], manifest: copy.manifest))
  { _ in }
  manager.connectivity(false, permitsDownloads: true)
  var finished = 0
  try await manager.inspect(copy.id) { done, count in
    finished = done; #expect(count == 1)
  }
  #expect(finished == 1)
  let denied: BookDetail = try Wire.decode(from: edition.detail)
  await #expect(throws: ReaderError.downloadDenied) {
    try await manager.inspect(copy.id) { done, _ in
      if done == 0 { manager.observePermissions(denied) }
    }
  }
  #expect(manager.books[copy.id]?.status == .revoked && manager.busy.isEmpty)
  #expect(await stub.all().count == 1)
  await manager.shutdown()
}

@Test @MainActor func aDenialBeforeTheFirstManifestArrivesPreventsRegistration() async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { _, _ in
    for await _ in gate.stream { break }
    return Response(200, data: try Wire.encode(copy.manifest))
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let manager = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  let task = Task { try await manager.enqueue(copy.book) }
  for _ in 0..<500 {
    if await !stub.all().isEmpty { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(manager.busy.contains(copy.id))
  manager.observePermissions(try Wire.decode(from: edition.detail))
  gate.continuation.finish()
  await #expect(throws: ReaderError.downloadDenied) { try await task.value }
  #expect(manager.books.isEmpty && manager.waiting.isEmpty && manager.active == nil)
  #expect(await stub.all().count == 1)
  await manager.shutdown()
}
