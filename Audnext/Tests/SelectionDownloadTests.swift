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
  let localQueue = try offline.queueEntries(for: entry)
  #expect(localQueue.count == 1 && localQueue[0].selection?.track.id == edition.second)
  #expect(localQueue[0].download == edition.version && localQueue[0].position == nil)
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
  await #expect(throws: ReaderError.downloadDenied) { _ = try await task.value }
  #expect(manager.books.isEmpty && manager.waiting.isEmpty && manager.active == nil)
  #expect(await stub.all().count == 1)
  await manager.shutdown()
}

@Test @MainActor func sparsePlaybackAsksBeforeSwitchingDevicesAndNeverRewindsOnASecondTap() async throws {
  let edition = Edition()
  var source = try authorizedBook(edition)
  source.selection = try DownloadSelection([2], ready: [2], manifest: source.manifest)
  source.downloaded = 1
  source.sync = try edition.grant()
  let copy = source
  let layout = copy.manifest.timeline
  let local = layout.position(at: 84_614)
  let remote = layout.position(at: 34_000)
  let file = copy.manifest.files[1]
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/download") { return Response(200, data: try Wire.encode(copy.manifest)) }
    if path.hasSuffix("/\(copy.book.id)") { return Response(200, data: try Wire.encode(copy.book)) }
    if path.hasSuffix("/progress") {
      return Response(200, data: try Wire.encode(ReadingProgress(itemId: copy.book.id, revision: 7, position: remote)))
    }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    if path == file.url { return Response(206, data: Data([2]), etag: file.etag, contentRange: "bytes 0-0/1") }
    return Response(404)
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
  try await downloads.audio.transfer(copy.manifest, api: api, selection: copy.selection) { _ in }
  try downloads.savePosition(local, synced: false)
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
  let entry = PlayRequest(copy.book.id, title: "海岸", download: copy.id)
  player.play(entry)
  await player.operation?.value
  let choice = try #require(player.resumeChoice)
  #expect(choice.local == local && choice.remote == remote && player.resumeRequiresStream)
  #expect(!player.hasSession && progress.pending == 0 && output.loads == 0)
  player.chooseResume(choice, useLocal: true)
  await player.operation?.value
  #expect(player.range == 60_000...150_000 && player.current?.selection?.track.id == edition.second)
  #expect(player.positionMs == 84_614 && player.state == .playing && output.loads == 1)
  player.setSleep(chapters: 1)
  let timer = player.sleep
  output.tick(27_251)
  // The first play can flush progress concurrently. Only reopening
  // the content, not a normal progress POST, counts as a new load.
  let requests = await stub.all().filter { $0.url?.path.hasSuffix("/sync/batches") != true }
  player.play(entry)
  await player.operation?.value
  #expect(player.positionMs == 87_251 && output.loads == 1)
  #expect(player.sleep == timer && player.state == .playing)
  let after = await stub.all().filter { $0.url?.path.hasSuffix("/sync/batches") != true }
  #expect(after.count == requests.count)
  #expect(downloads.localMatch(entry.resuming(remote)) == nil)
  #expect(downloads.hasPosition(local, item: copy.book.id))
  #expect(!downloads.hasPosition(remote, item: copy.book.id))
  #expect(!downloads.hasPosition(local, item: ReaderID()))
  await player.shutDown()
  await downloads.shutdown()
}

private func fiveFileDownload() throws -> OfflineBook {
  let edition = Edition()
  let tracks = (1...5).map {
    Track(trackId: ReaderID(), ordinal: $0, offsetMs: Int64($0 - 1) * 30_000, durationMs: 30_000, label: nil)
  }
  let layout = try Timeline(
    mediaVersionId: edition.version,
    durationMs: 150_000,
    tracks: tracks,
    chapters: [
      Chapter(chapterId: ReaderID(), title: "起点", startMs: 0, endMs: 30_000),
      Chapter(chapterId: ReaderID(), title: "上半", startMs: 30_000, endMs: 41_000),
      Chapter(chapterId: ReaderID(), title: "下半", startMs: 41_000, endMs: 60_000),
      Chapter(chapterId: ReaderID(), title: "中场", startMs: 60_000, endMs: 90_000),
      Chapter(chapterId: ReaderID(), title: "终点", startMs: 90_000, endMs: 150_000),
    ]
  )
  let text = String(decoding: edition.detail, as: UTF8.self)
    .replacingOccurrences(of: edition.layout, with: String(decoding: try Wire.encode(layout), as: UTF8.self))
    .replacingOccurrences(of: #""download":false"#, with: #""download":true"#)
  let book: BookDetail = try Wire.decode(from: Data(text.utf8))
  let files = tracks.map { track in
    let id = ReaderID()
    let digest = Wire.digest(Data([UInt8(track.ordinal)]))
    return DownloadFile(
      resourceId: id,
      trackIds: [track.id],
      url: "/api/v1/media/\(edition.version)/downloads/\(id)",
      contentType: "audio/wav",
      lengthBytes: 1,
      etag: "\"\(digest)\"",
      sha256: digest
    )
  }
  let manifest = DownloadManifest(
    itemId: book.id,
    mediaVersionId: edition.version,
    timeline: layout,
    offlineValidUntil: Date().addingTimeInterval(3600),
    files: files
  )
  var copy = OfflineBook(book: book, manifest: manifest, checkedAt: Date(), status: .ready, downloaded: 3, total: 5)
  copy.selection = try DownloadSelection([2, 4, 5], ready: [2, 4, 5], manifest: manifest)
  try copy.validate(device: Fixture.device)
  return copy
}

@Test func nonAdjacentOfflineEntriesRetainOriginalBookTimeAndEditionAwareLists() async throws {
  var copy = try fiveFileDownload()
  let book = copy.book
  let layout = copy.manifest.timeline
  let tracks = layout.tracks
  let start = PlayRequest(book.id, title: book.title, download: copy.id)
  let queue = try copy.selectedQueue(start.resuming(layout.position(at: 45_321)), local: nil)
  #expect(queue.current.position?.trackMs == 15_321)
  #expect(queue.following.compactMap { $0.selection?.track.ordinal } == [4, 5])
  let marker = LocalResume(position: layout.position(at: 59_999), updatedAt: Date(), localOnly: true)
  let resumed = try copy.selectedQueue(start, local: marker)
  #expect(resumed.current.position == layout.position(at: 90_000))
  #expect(resumed.preceding?.first?.selection?.track.ordinal == 2)
  #expect(throws: ReaderError.missingTrack) {
    try copy.selectedQueue(start.resuming(layout.position(at: 60_000)), local: nil)
  }
  let members = tracks.reversed().map {
    CollectionEntry(
      itemId: book.id,
      title: book.title,
      sourceTrackId: ReaderID(),
      track: $0,
      mediaVersionId: copy.id,
      trackCurrent: true,
      preview: nil
    )
  }
  let all = CollectionEntry(
    itemId: book.id,
    title: book.title,
    sourceTrackId: nil,
    track: nil,
    mediaVersionId: nil,
    trackCurrent: nil,
    preview: nil
  )
  let list = BookCollection(collectionId: ReaderID(), revision: 1, name: "海岸", items: [all] + members)
  let licensed = try #require(LocalListOrder(list).licensed([copy]))
  let plan = try await CollectionPlayback.prepare(licensed, offline: true)
  #expect(plan.requests.compactMap { $0.selection?.track.ordinal } == [2, 4, 5])
  #expect(plan.requests.allSatisfy { $0.download == copy.id })
  copy.status = .revoked
  #expect(LocalListOrder(list).licensed([copy]) == nil)
}

@Test(arguments: ["continuous", "explicit", "edited", "restored", "corrupt"])
@MainActor func playCompletedFilesWhileTheRemainingDownloadIsInFlight(mode: String) async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { request, count in
    let path = request.url?.path ?? ""
    if request.httpMethod == "DELETE" { return Response(204) }
    if path.hasSuffix("/download") { return Response(200, data: try Wire.encode(copy.manifest)) }
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: try Wire.encode(copy.book)) }
    if path.hasSuffix("/progress") {
      return Response(200, data: try Wire.encode(ReadingProgress(itemId: edition.item, revision: 0, position: nil)))
    }
    if path.hasSuffix("/sessions") { return Response(201, data: edition.playback()) }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    guard let index = copy.manifest.files.firstIndex(where: { $0.url == path }) else { return Response(404) }
    if index == 1 { for await _ in gate.stream { break } }
    return Response(
      206,
      data: Data([mode == "corrupt" && index == 1 && count == 1 ? 0 : UInt8(index + 1)]),
      etag: copy.manifest.files[index].etag,
      contentRange: "bytes 0-0/1"
    )
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
  player.restoreQueue(from: files)
  try await downloads.enqueue(copy.book)
  for _ in 0..<500 {
    if await stub.count(copy.manifest.files[1].url) == 1 { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  let live = try #require(downloads.books[copy.id])
  try #require(live.valid && live.selection?.ready == [1])
  #expect(downloads.active == copy.id)
  let entry = PlayRequest(copy.book.id, title: copy.book.title, download: copy.id)
  let alternative = PlayRequest(ReaderID(), title: "不同的专辑")
  if mode == "explicit" {
    let track = try #require(try downloads.queueEntries(for: entry).first)
    player.play(track, then: [])
  } else {
    player.play(entry)
  }
  await player.operation?.value
  #expect(player.current?.selection?.track.ordinal == 1 && player.state == .playing && player.queue.isEmpty)
  output.tick(7_111)
  player.userSeek(12_345)
  let back = try #require(player.returnPoint)
  if mode == "edited" {
    let anchor = try #require(player.queueAnchor)
    #expect(try player.enqueue([alternative], placement: .end, at: anchor) == 1)
  }
  let automatic = mode != "explicit" && mode != "edited"
  let saved = try #require(try SavedPlaybackQueue.read(from: files))
  #expect(saved.growingDownload == (automatic ? copy.id : nil))
  #expect(saved.current.position?.bookMs == 12_345)
  if mode == "restored" { await player.shutDown() }
  gate.continuation.finish()
  for _ in 0..<500 {
    if downloads.active == nil { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  if mode == "corrupt" {
    let interrupted = try #require(downloads.books[copy.id])
    try #require(interrupted.status == .damaged && interrupted.valid && interrupted.downloaded == 1)
    #expect(interrupted.damagedTracks == [2] && interrupted.selection?.ready == [1])
    #expect(player.queue.isEmpty && player.state == .playing)
    await #expect(throws: ReaderError.missingTrack) {
      try await downloads.file(copy.id, track: copy.manifest.timeline.tracks[1])
    }
    downloads.resume(copy.id)
    for _ in 0..<500 {
      if downloads.active == nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await stub.count(copy.manifest.files[0].url) == 1)
    #expect(await stub.count(copy.manifest.files[1].url) == 2)
    #expect(downloads.books[copy.id]?.damagedTracks == nil)
  }
  #expect(downloads.books[copy.id]?.status == .ready && downloads.books[copy.id]?.selection == nil)
  if mode == "restored" {
    let inventory = try DownloadInventory(files: files, identity: api.identity)
    let restored = try #require(try inventory.playback.get())
    #expect(restored.following.isEmpty && restored.growingDownload == copy.id)
    let nextProgress = try ProgressQueue(api: api, files: files)
    let fresh = try Downloads(api: api, files: files, sessions: sessions, progress: nextProgress, inventory: inventory)
    fresh.connectivity(false, permitsDownloads: true)
    nextProgress.connected = false
    await api.setConnectivity(false)
    let other = ReaderPlayer(
      api: api,
      sessions: sessions,
      progress: nextProgress,
      output: OutputStub(),
      downloads: fresh
    )
    other.networkAvailable = false
    other.restoreQueue(from: files, inventory: inventory)
    other.play(
      restored.current,
      then: restored.following,
      precededBy: restored.preceding ?? [],
      continuingDownload: restored.growingDownload
    )
    await other.operation?.value
    #expect(other.current?.selection?.track.ordinal == 1 && other.positionMs == 12_345)
    #expect(other.queue.first?.selection?.track.id == edition.second)
    #expect(other.state == .playing && other.savedQueue?.growingDownload == copy.id)
    await other.shutDown()
    await fresh.shutdown()
    await downloads.shutdown()
    return
  }
  #expect(player.current?.selection?.track.ordinal == 1 && player.positionMs == 12_345 && output.loads == 1)
  if mode == "continuous" || mode == "corrupt" {
    #expect(player.queue.first?.selection?.track.id == edition.second)
    player.setSleep(chapters: 2)
    let timer = player.sleep
    player.play(entry)
    await player.operation?.value
    #expect(player.positionMs == 12_345 && output.loads == 1 && player.sleep == timer)
    let updated = try #require(player.returnPoint)
    #expect(updated.point.bookMs == 7_111 && updated.expires == back.expires)
    player.undoSeek(updated)
    #expect(player.positionMs == 7_111)
    let anchor = try #require(player.queueAnchor)
    let edit = try #require(player.clearUpcoming(at: anchor))
    #expect(player.growingSelection == nil)
    player.undoQueueEdit(edit)
    #expect(player.savedQueue?.growingDownload == copy.id)
    #expect(player.queue.first?.selection?.track.id == edition.second && player.sleep == timer)
    player.next()
    await player.operation?.value
    #expect(player.state == .playing && player.current?.selection?.track.id == edition.second)
  } else if mode == "edited" {
    #expect(player.queue == [alternative])
  } else {
    #expect(player.queue.isEmpty)
  }
  await player.shutDown()
  await downloads.shutdown()
}

@Test func transferMarkersCannotPromoteUnrequestedStaleOrUnverifiedFiles() throws {
  var copy = try authorizedBook(Edition())
  copy.status = .incomplete
  copy.downloaded = 0
  let token = ReaderID()
  copy.transferId = token
  try copy.restore(DownloadCheckpoint(transfer: ReaderID(), through: 2, bytes: 2))
  #expect(copy.selection == nil && !copy.valid)
  #expect(throws: ReaderError.invalidResponse) {
    try copy.restore(DownloadCheckpoint(transfer: token, through: 2, bytes: 1))
  }
  #expect(copy.selection == nil && !copy.valid)
  copy.selection = try DownloadSelection([2], manifest: copy.manifest)
  #expect(throws: ReaderError.invalidResponse) {
    try copy.restore(DownloadCheckpoint(transfer: token, through: 1, bytes: 1))
  }
  try copy.restore(DownloadCheckpoint(transfer: token, through: 2, bytes: 1))
  #expect(copy.valid && copy.selection?.ready == [2])
  try copy.choose(nil)
  #expect(copy.transferId == nil && copy.selection?.requested == [1, 2])
  try copy.restore(DownloadCheckpoint(transfer: token, through: 2, bytes: 2))
  #expect(copy.selection?.ready == [2])
}

@Test @MainActor func replacingAnEarlierTrackKeepsTheRestOfTheInventoryReadableAfterForcedQuit() async throws {
  let copy = try fiveFileDownload()
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if request.httpMethod == "DELETE" { return Response(204) }
    if path.hasSuffix("/download") { return Response(200, data: try Wire.encode(copy.manifest)) }
    if path.hasSuffix("/\(copy.book.id)") { return Response(200, data: try Wire.encode(copy.book)) }
    guard let index = copy.manifest.files.firstIndex(where: { $0.url == path }) else { return Response(404) }
    if index == 0 { for await _ in gate.stream { break } }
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
  let downloads = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  try await downloads.audio.transfer(copy.manifest, api: api, selection: copy.selection) { _ in }
  let url = try await downloads.audio.verifiedURL(copy.manifest.files[1], version: copy.id)
  try Data([99]).write(to: url)
  try await downloads.enqueue(copy.book)
  for _ in 0..<500 {
    if await stub.count(copy.manifest.files[0].url) > 0 { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(await stub.count(copy.manifest.files[0].url) == 1)
  #expect(await stub.count(copy.manifest.files[1].url) == 2)
  #expect(try Data(contentsOf: url) == Data([2]))
  let interrupted = try DownloadInventory(files: files, identity: api.identity)
  #expect(!interrupted.damaged)
  #expect(interrupted.books[copy.id]?.selection?.ready == [2, 4, 5])
  #expect(interrupted.books[copy.id]?.downloaded == 3)
  #expect(interrupted.waitingForStartup == [copy.id])
  downloads.pause(copy.id)
  gate.continuation.finish()
  await downloads.shutdown()
}

@Test func supersededMarkerMustNotRecreateAGapInAPartialDownload() throws {
  var copy = try fiveFileDownload()
  try copy.choose(nil)
  let token = ReaderID()
  copy.transferId = token
  try copy.restore(DownloadCheckpoint(transfer: token, through: 2, bytes: 4))
  #expect(copy.selection?.ready == [2, 4, 5])
  #expect(copy.downloaded == 3)
  try copy.restore(DownloadCheckpoint(transfer: token, through: 1, bytes: 4))
  #expect(copy.selection?.ready == [1, 2, 4, 5])
  #expect(copy.downloaded == 4)
}

@Test func pausedDownloadOnlyNeedsAttentionIfTheReadyTracksAreBlocked() throws {
  var copy = try fiveFileDownload()
  try copy.choose(nil)
  #expect(copy.hasLocalAudio && copy.valid && !copy.needsAttention)
  #expect(copy.label == "已暂停 · 部分可听")
  copy.checkedAt = Date().addingTimeInterval(-31 * 86_400)
  #expect(copy.needsAttention && copy.needsCheck() && !copy.valid)
  #expect(copy.label == "已暂停 · 许可已过期")
  copy.selection?.ready = []
  #expect(!copy.needsAttention && !copy.needsCheck() && !copy.valid)
  #expect(copy.label == "已暂停")
}

@Test(arguments: ["finish", "cancel", "revoke"])
@MainActor func damagedTracksAreIsolatedWithoutChangingTheEditionOrItsLicense(action: String) async throws {
  var source = try fiveFileDownload()
  try source.choose(nil)
  source.finishTransfer()
  let copy = source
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
  try files.save(copy, as: copy.file)
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  let originalExpiry = try #require(downloads.books[copy.id]?.expires)
  let tracks = copy.manifest.timeline.tracks
  try await downloads.audio.transfer(copy.manifest, api: api) { _ in }
  let first = try await downloads.file(copy.id, track: tracks[0])
  let third = try await downloads.file(copy.id, track: tracks[2])
  try FileManager.default.removeItem(at: first)
  try Data([42]).write(to: third, options: .atomic)
  downloads.connectivity(false, permitsDownloads: true)
  progress.connected = false
  let deniedData = String(decoding: try Wire.encode(copy.book), as: UTF8.self)
    .replacingOccurrences(of: #""download":true"#, with: #""download":false"#)
  let denied: BookDetail = try Wire.decode(from: Data(deniedData.utf8))
  var finished = 0
  do {
    try await downloads.inspect(copy.id) { done, count in
      #expect(count == 5)
      finished = done
      if done == 1 {
        if action == "cancel" { throw CancellationError() }
        if action == "revoke" { downloads.observePermissions(denied) }
      }
    }
    Issue.record("Missing audio must be reported")
  } catch is CancellationError {
    #expect(action == "cancel")
  } catch {
    #expect((error as? ReaderError) == (action == "revoke" ? .downloadDenied : .damagedAudio))
  }
  #expect(finished == (action == "finish" ? 5 : 1))
  let snapshot = try DownloadInventory(files: files, identity: api.identity)
  let checked = try #require(snapshot.books[copy.id])
  #expect(!snapshot.damaged)
  if action == "revoke" {
    #expect(!checked.valid && checked.status == .revoked)
    #expect(throws: ReaderError.downloadDenied) { try checked.authorize() }
  } else {
    #expect(checked.valid && checked.needsAttention && checked.status == .damaged)
    #expect(checked.damagedTracks == (action == "finish" ? [1, 3] : [1]))
    #expect(checked.manifest.timeline == copy.manifest.timeline && checked.expires == originalExpiry)
    let allowed = try await downloads.file(copy.id, track: tracks[3])
    #expect(try Data(contentsOf: allowed) == Data([4]))
    if action == "cancel" {
      await #expect(throws: ReaderError.damagedAudio) { try await downloads.file(copy.id, track: tracks[2]) }
    }
    let entry = PlayRequest(copy.book.id, title: copy.book.title, download: copy.id)
    let queue = try downloads.queueEntries(for: entry)
    #expect(queue.compactMap { $0.selection?.track.ordinal } == [2, 4, 5])
    let partial = try #require(downloads.books[copy.id])
    #expect(partial.downloaded == 3 && partial.targetBytes == 5 && partial.damagedTracks == [1, 3])
    #expect(partial.repairDescription?.contains("1、3") == true)
    var blocked = partial
    blocked.checkedAt = Date().addingTimeInterval(-31 * 86_400)
    #expect(!blocked.valid)
    #expect(throws: ReaderError.offlineExpired) { try blocked.authorize() }
    blocked = partial
    blocked.damagedTracks = nil
    #expect(!blocked.valid)
    #expect(throws: ReaderError.damagedAudio) { try blocked.authorize() }
    blocked.damagedTracks = [4]
    #expect(throws: ReaderError.invalidResponse) { try blocked.validate(device: api.identity.deviceId) }
    var restored = partial
    restored.finishTransfer()
    #expect(restored.valid && restored.damagedTracks == nil && restored.selection == nil)
  }
  #expect(await stub.all().count == 5)
  await downloads.shutdown()
}

@Test func localChapterFilterUsesFileOffsetsAndKeepsTheOriginalNumbers() async throws {
  let copy = try fiveFileDownload()
  let layout = copy.manifest.timeline
  // Chapter 2 and chapter 3 are both in file 2. Chapter 4 is in
  // file 3, and chapter 5 spans files 4 and 5 but starts in file 4.
  let chapters = ChapterSearch(term: "", reversed: false, available: copy.selection?.ready)
  #expect(try await chapters.results(in: layout) == [1, 2, 4])
  let reverse = ChapterSearch(term: "２、3-5", reversed: true, available: [2, 4])
  #expect(try await reverse.results(in: layout) == [4, 2, 1])
  let unavailable = ChapterSearch(term: "终点", reversed: false, available: [5])
  #expect(try await unavailable.results(in: layout).isEmpty)
  let missing = ChapterSearch(term: "", reversed: false, available: [])
  #expect(try await missing.results(in: layout).isEmpty)
  let tracks = try await TrackResults.matching("2-5", in: layout, available: copy.selection?.ready)
  #expect(tracks.tracks.map(\.ordinal) == [2, 4, 5])
}

@Test @MainActor func localTrackFilterDistinguishesWholeUnavailableAndPartialCopies() async throws {
  let source = try fiveFileDownload()
  let api = try Fixture.client(Stub { _, _ in throw ReaderError.network })
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  func open() throws -> Downloads { try Downloads(api: api, files: files, sessions: sessions, progress: progress) }
  #expect(try open().localTracks(in: source.book) == nil)
  try files.save(source, as: source.file)
  let downloaded = try open()
  let partial = try #require(downloaded.localTracks(in: source.book))
  #expect(partial.available == [2, 4, 5] && partial.version == source.id)
  downloaded.connectivity(false, permitsDownloads: false)
  #expect(downloaded.localTracks(in: source.book) == nil)
  var full = source
  try full.choose(nil)
  full.finishTransfer()
  try files.save(full, as: full.file)
  let all = try #require(try open().localTracks(in: full.book))
  #expect(all.available == nil && all.version == full.id)
  full.checkedAt = Date().addingTimeInterval(-31 * 86_400)
  try files.save(full, as: full.file)
  #expect(try open().localTracks(in: full.book) == nil)
  await downloaded.shutdown()
}

@Test @MainActor func changingSourceDoesNotMarkUndownloadedNeighborsAsLocal() async throws {
  let edition = Edition()
  var source = try authorizedBook(edition)
  source.selection = try DownloadSelection([1], ready: [1], manifest: source.manifest)
  source.downloaded = 1
  let copy = source
  let layout = copy.manifest.timeline
  let stub = Stub { request, _ in
    let path = request.url?.path ?? ""
    if path.hasSuffix("/\(edition.item)") { return Response(200, data: try Wire.encode(copy.book)) }
    if path.hasSuffix("/sessions") {
      struct Open: Decodable { let startPosition: Position? }
      let value: Open = try Wire.decode(from: #require(request.httpBody))
      let ms = value.startPosition?.bookMs ?? 0
      return Response(201, data: edition.playback(at: ms, start: ms))
    }
    if path.hasSuffix("/close") { return Response(200, data: Data(edition.lease("closed").utf8)) }
    if path.hasSuffix("/sync/batches") { return try Edition.receipt(#require(request.httpBody)) }
    if path == copy.manifest.files[0].url {
      return Response(206, data: Data([1]), etag: copy.manifest.files[0].etag, contentRange: "bytes 0-0/1")
    }
    return Response(404)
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
  try await downloads.audio.transfer(copy.manifest, api: api, selection: copy.selection) { _ in }
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
  player.restoreQueue(from: files)
  let entries = layout.tracks.map {
    PlayRequest(edition.item, title: copy.book.title, selection: TrackSelection(version: edition.version, track: $0))
  }
  player.play(entries[0], then: [entries[1]])
  await player.operation?.value
  output.tick(8_923)
  player.pause()
  downloads.connectivity(false, permitsDownloads: true)
  player.changeSource(to: nil)
  await player.operation?.value
  #expect(player.positionMs == 8_923 && player.offline?.version == copy.id && player.state == .paused)
  #expect(player.queue == [entries[1]] && player.savedQueue?.following == [entries[1]])
  #expect(!player.jumpToQueuedEpisode(entries[1].resuming(layout.position(at: 64_325))))
  #expect(await stub.count(copy.manifest.files[1].url) == 0)
  player.resume()
  player.next()
  await player.operation?.value
  #expect(player.current?.selection?.track.ordinal == 2 && player.offline == nil && player.positionMs == 60_000)
  #expect(player.state == .playing && player.preceding.first?.download == copy.id)
  await player.shutDown()
  await downloads.shutdown()
}

@Test(arguments: ["pause", "pauseAll", "continue"])
@MainActor func pauseWhileReadingTheInitialManifestSurvivesRestart(_ action: String) async throws {
  let copy = try authorizedBook(Edition())
  let gate = AsyncStream<Void>.makeStream()
  let requested = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { _, _ in
    requested.continuation.finish()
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
  manager.networkPolicy(wifiOnly: true, available: false)
  let request = Task { try await manager.enqueue(copy.book, tracks: [copy.manifest.timeline.tracks[1].id]) }
  for await _ in requested.stream { break }
  #expect(manager.canPauseAll)
  if action == "pause" { manager.pause(copy.id) } else { manager.pauseAll() }
  #expect(!manager.canPauseAll)
  if action == "continue" { manager.resumeAll() }
  gate.continuation.finish()
  let outcome = try await request.value
  #expect(outcome == (action == "continue" ? .queued : .paused))
  let expected = action == "continue" ? [copy.id] : []
  #expect(manager.waiting == expected)
  #expect(manager.books[copy.id]?.selection?.requested == [2])
  #expect(try DownloadInventory(files: files, identity: api.identity).waitingForStartup == expected)
  #expect(await stub.all().count == 1 && manager.active == nil)
  await manager.shutdown()
}

@Test(arguments: [true, false])
@MainActor func resumeDuringCancellationDoesNotDropTheActiveDownload(_ all: Bool) async throws {
  let copy = try authorizedBook(Edition())
  let started = AsyncStream<Void>.makeStream()
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { request, _ in
    if request.url?.path.hasSuffix("/download") == true { return Response(200, data: try Wire.encode(copy.manifest)) }
    started.continuation.finish()
    for await _ in gate.stream { break }
    return Response(200, data: try Wire.encode(copy.book))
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
  try await manager.enqueue(copy.book)
  for await _ in started.stream { break }
  try #require(manager.active == copy.id)
  if all { manager.pauseAll() } else { manager.pause(copy.id) }
  manager.networkPolicy(wifiOnly: true, available: false)
  if all { manager.resumeAll() } else { manager.resume(copy.id) }
  gate.continuation.finish()
  for _ in 0..<200 where manager.active != nil { try await Task.sleep(for: .milliseconds(5)) }
  #expect(manager.waiting == [copy.id] && manager.active == nil)
  #expect(try DownloadInventory(files: files, identity: api.identity).waitingForStartup == [copy.id])
  await manager.shutdown()
}

@Test(arguments: [OfflineBook.Status.revoked, .changed, .ready])
@MainActor func aWholeDownloadNeverReportsAQueueThatDidNotStart(_ status: OfflineBook.Status) async throws {
  var copy = try authorizedBook(Edition())
  copy.status = status
  let stub = Stub { _, _ in throw ReaderError.invalidResponse }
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
  if status == .ready {
    #expect(try await manager.enqueue(copy.book) == .available)
  } else {
    await #expect(throws: status == .revoked ? ReaderError.downloadDenied : ReaderError.mediaChanged) {
      _ = try await manager.enqueue(copy.book)
    }
  }
  #expect(manager.waiting.isEmpty && manager.active == nil)
  #expect(await stub.all().isEmpty)
  await manager.shutdown()
}
