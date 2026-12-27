import Foundation
import Testing

@testable import AudnextCore

private func fileEntry(_ data: Data, edition: Edition, second: Bool = false) -> DownloadFile {
  let id = ReaderID()
  let digest = Wire.digest(data)
  return DownloadFile(
    resourceId: id,
    trackIds: [second ? edition.second : edition.first],
    url: "/api/v1/media/\(edition.version)/downloads/\(id)",
    contentType: "audio/wav",
    lengthBytes: Int64(data.count),
    etag: "\"\(digest)\"",
    sha256: digest
  )
}

@Test func onlyAppendVerifiedRanges() throws {
  let edition = Edition()
  let file = fileEntry(Data(repeating: 37, count: ByteRange.maximum + 5), edition: edition)
  let range = try ByteRange(file: file, offset: Int64(ByteRange.maximum))
  let last = Data(repeating: 37, count: 5)
  let content = "bytes 524288-524292/524293"
  let valid = Response(206, data: last, etag: file.etag, contentRange: content)
  #expect(try range.verified(valid) == last)
  for wrong in [
    Response(200, data: last, etag: file.etag),
    Response(206, data: last, etag: "W/" + file.etag, contentRange: content),
    Response(206, data: last, etag: file.etag, contentRange: "bytes 0-4/524293"),
    Response(206, data: last.dropLast(), etag: file.etag, contentRange: content),
    Response(416),
  ] {
    #expect(throws: ReaderError.mediaChanged) { try range.verified(wrong) }
  }
}

@Test func interruptedTransferAndCorruptFile() async throws {
  let edition = Edition()
  let audio = Data(repeating: 81, count: ByteRange.maximum + 3)
  let entry = fileEntry(audio, edition: edition)
  let layout = try Timeline(
    mediaVersionId: edition.version,
    durationMs: 60_000,
    tracks: [Track(trackId: edition.first, ordinal: 1, offsetMs: 0, durationMs: 60_000, label: "上集")]
  )
  let manifest = DownloadManifest(
    itemId: edition.item,
    mediaVersionId: edition.version,
    timeline: layout,
    offlineValidUntil: Date().addingTimeInterval(3600),
    files: [entry]
  )
  let stub = Stub { request, count in
    #expect(request.url?.path == entry.url)
    #expect(request.value(forHTTPHeaderField: "If-Range") == entry.etag)
    let last = count > 1
    let start = last ? ByteRange.maximum : 0
    let end = last ? audio.count - 1 : ByteRange.maximum - 1
    #expect(request.value(forHTTPHeaderField: "Range") == "bytes=\(start)-\(end)")
    if count == 2 { throw ReaderError.network }
    return Response(
      206,
      data: audio.subdata(in: start..<(end + 1)),
      etag: entry.etag,
      contentRange: "bytes \(start)-\(end)/\(audio.count)"
    )
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  let root = files.folder.deletingLastPathComponent().deletingLastPathComponent()
  defer { try? FileManager.default.removeItem(at: root) }
  let storage = AudioFiles(files)
  await #expect(throws: ReaderError.network) { try await storage.transfer(manifest, api: api) { _ in } }
  await #expect(throws: ReaderError.damagedAudio) { try await storage.verifiedURL(entry, version: edition.version) }
  try await storage.transfer(manifest, api: api) { _ in }
  let url = try await storage.verifiedURL(entry, version: edition.version)
  #expect(try Data(contentsOf: url) == audio)
  #expect(await stub.count(entry.url) == 3)
  let other = ReaderIdentity(origin: Fixture.origin, userId: ReaderID(), deviceId: Fixture.device)
  let isolated = AudioFiles(try DeviceFiles(identity: other, root: root))
  await #expect(throws: ReaderError.damagedAudio) { try await isolated.verifiedURL(entry, version: edition.version) }
  try Data(repeating: 0, count: audio.count).write(to: url)
  await #expect(throws: ReaderError.damagedAudio) { try await storage.verifiedURL(entry, version: edition.version) }
}

func authorizedBook(_ edition: Edition) throws -> OfflineBook {
  let json = String(decoding: edition.detail, as: UTF8.self)
    .replacingOccurrences(of: #""download":false"#, with: #""download":true"#)
  let detail: BookDetail = try Wire.decode(from: Data(json.utf8))
  let layout = try #require(detail.timeline)
  let entry = fileEntry(Data([1]), edition: edition)
  let manifest = DownloadManifest(
    itemId: edition.item,
    mediaVersionId: edition.version,
    timeline: layout,
    offlineValidUntil: Date().addingTimeInterval(3600),
    files: [entry, fileEntry(Data([2]), edition: edition, second: true)]
  )
  let total = try manifest.validate(for: detail)
  return OfflineBook(
    book: detail,
    manifest: manifest,
    checkedAt: Date(),
    status: .ready,
    downloaded: total,
    total: total
  )
}

@Test func offlineExpiryAndRevocation() throws {
  var copy = try authorizedBook(Edition())
  try copy.authorize()
  copy.checkedAt = Date().addingTimeInterval(-31 * 86_400)
  #expect(throws: ReaderError.offlineExpired) { try copy.authorize() }
  copy.checkedAt = Date().addingTimeInterval(3600)
  #expect(throws: ReaderError.offlineExpired) { try copy.authorize() }
  copy.checkedAt = Date()
  copy.status = .revoked
  #expect(throws: ReaderError.downloadDenied) { try copy.authorize() }
}

@Test @MainActor func resumeOnlyInterruptedTransfersForThisDevice() async throws {
  let stub = Stub { _, _ in throw ReaderError.network }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  var copy = try authorizedBook(Edition())
  copy.downloaded = 0
  copy.status = .incomplete
  try files.save(copy, as: copy.file)
  func restart() throws -> Downloads {
    let manager = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
    manager.networkPolicy(wifiOnly: true, available: false)
    manager.connectivity(true, permitsDownloads: true)
    return manager
  }
  let one = try restart()
  one.resume(copy.id)
  let two = try restart()
  #expect(two.waiting == [copy.id])
  #expect(two.needsWiFi)
  #expect(two.active == nil)
  two.pause(copy.id)
  let three = try restart()
  #expect(three.waiting.isEmpty)
  #expect(await stub.all().isEmpty)
}

@Test @MainActor func localOnlyResumeDoesNotOverrideAnotherDevice() async throws {
  let edition = Edition()
  var copy = try authorizedBook(edition)
  copy.sync = try edition.grant()
  let detail = try Wire.encode(copy.book)
  let manifest = try Wire.encode(copy.manifest)
  let layout = copy.manifest.timeline
  let local = layout.position(at: 10_000)
  let remote = layout.position(at: 64_500)
  let choice = OfflineResumeChoice(item: edition.item, local: local, remote: remote, revision: 7)
  let stub = Stub { request, count in
    let path = request.url?.path ?? ""
    #expect(request.httpMethod == "GET")
    if path.hasSuffix("/download") { return Response(200, data: manifest) }
    if path.hasSuffix("/progress") {
      let changed = count > 3
      let state = ReadingProgress(itemId: edition.item, revision: changed ? 8 : 7, position: remote)
      return Response(200, data: try Wire.encode(state))
    }
    if path.hasSuffix("/skip-settings") { return Response(404) }
    return Response(200, data: detail)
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
  try downloads.savePosition(local, synced: false)
  let player = ReaderPlayer(
    api: api,
    sessions: sessions,
    progress: progress,
    output: OutputStub(),
    downloads: downloads
  )
  player.play(PlayRequest(edition.item, title: "海岸", download: edition.version))
  await player.operation?.value
  #expect(player.resumeChoice == choice)
  #expect(!player.hasSession)
  #expect(progress.pending == 0)
  for useLocal in [true, false] {
    let opened = try await downloads.start(edition.version, decision: .init(choice: choice, useLocal: useLocal))
    #expect(opened.position == (useLocal ? local : remote))
  }
  player.chooseResume(choice, useLocal: true)
  await player.operation?.value
  #expect(player.resumeChoice?.revision == 8)
  #expect(!player.hasSession)
  #expect(progress.pending == 0)
  await player.shutDown()
}

@Test @MainActor func offlineSeekKeepsTheVerifiedFileUntilTheTrackChanges() async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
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
  try await downloads.audio.transfer(copy.manifest, api: api) { _ in }
  downloads.connectivity(false, permitsDownloads: true)
  progress.connected = false
  let audio = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: audio, downloads: downloads)
  player.networkAvailable = false
  player.play(PlayRequest(edition.item, title: "海岸", download: edition.version))
  await player.operation?.value
  let old = try #require(audio.current)
  player.seek(25_000)
  player.seek(0)
  audio.event?(old, .ended)
  #expect(downloads.localBooks(matching: "海岸", library: nil).map(\.id) == [edition.version])
  #expect(downloads.localBooks(matching: "海岸", library: ReaderID()).isEmpty)
  #expect(audio.seeks == 2)
  #expect(audio.loads == 1)
  #expect(player.state == .playing)
  #expect(player.positionMs == 0)
  player.seek(65_000)
  await player.operation?.value
  #expect(audio.loads == 2)
  #expect(audio.mediaMs == 5000)
  #expect(downloads.positions[edition.version]?.position.bookMs == 65_000)
  let revoked: BookDetail = try Wire.decode(from: edition.detail)
  downloads.observePermissions(revoked)
  #expect(downloads.localBooks(matching: "", library: nil).isEmpty)
  audio.tick(5500)
  #expect(!player.wantsPlayback)
  #expect(player.state == .failed(ReaderError.message(ReaderError.downloadDenied)))
  #expect(audio.current == nil)
  #expect(await stub.all().count == 2)
  await player.shutDown()
}

@Test @MainActor func explicitOfflineQueueCanContinueAcrossAlbumsWithoutAutomaticStreamSwitching() async throws {
  let first = try authorizedBook(Edition())
  let second = try authorizedBook(Edition())
  let copies = [first, second]
  let stub = Stub { request, _ in
    let copy = try #require(copies.first { request.url?.path.contains($0.id.description) == true })
    let index = try #require(copy.manifest.files.firstIndex { $0.url == request.url?.path })
    let file = copy.manifest.files[index]
    return Response(206, data: Data([UInt8(index + 1)]), etag: file.etag, contentRange: "bytes 0-0/1")
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  for copy in copies { try files.save(copy, as: copy.file) }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  for copy in copies { try await downloads.audio.transfer(copy.manifest, api: api) { _ in } }
  downloads.connectivity(false, permitsDownloads: true)
  progress.connected = false
  await api.setConnectivity(false)
  let audio = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: audio, downloads: downloads)
  player.restoreQueue(from: files)
  player.networkAvailable = false
  player.switchOnDisconnect = false
  let start = PlayRequest(first.book.id, title: "第一本", download: first.id)
  let continuation = PlayRequest(second.book.id, title: "第二本")
  let missing = PlayRequest(ReaderID(), title: "尚未下载")
  player.play(start, then: [continuation, missing])
  await player.operation?.value
  #expect(player.state == .playing && player.offline?.version == first.id)
  player.advanceQueue()
  await player.operation?.value
  #expect(player.state == .playing && player.offline?.version == second.id)
  #expect(player.savedQueue?.current.download == second.id && player.queue == [missing])
  player.advanceQueue()
  await player.operation?.value
  #expect(player.waitingForConnection && player.current == missing && player.preceding.count == 2)
  #expect(player.canPrevious && player.timeline == nil)
  player.previous()
  await player.operation?.value
  #expect(player.offline?.version == second.id && player.state == .playing)
  player.pause()
  player.advanceQueue()
  await player.operation?.value
  #expect(player.state == .paused && player.waitingForConnection && !player.wantsPlayback)
  player.networkAvailable = true
  player.reconnect()
  #expect(player.state == .paused && player.waitingForConnection && player.operation == nil)
  player.networkAvailable = false
  player.previous()
  await player.operation?.value
  #expect(player.offline?.version == second.id && player.state == .paused)
  player.selectEntry(start.id, startPlayback: true)
  await player.operation?.value
  #expect(player.state == .playing && player.offline?.version == first.id && player.queue.count == 2)
  #expect(await stub.all().count == 4)
  await player.shutDown()
}

@Test func editionAwareReadingLists() async throws {
  let edition = Edition()
  var copy = try authorizedBook(edition)
  let timeline = copy.manifest.timeline
  let old = ReaderID()
  let early = CollectionEntry(
    itemId: edition.item,
    title: "海岸",
    sourceTrackId: old,
    track: timeline.tracks[0],
    mediaVersionId: edition.version,
    trackCurrent: true,
    preview: nil
  )
  let later = CollectionEntry(
    itemId: edition.item,
    title: "海岸",
    sourceTrackId: edition.second,
    track: timeline.tracks[1],
    mediaVersionId: edition.version,
    trackCurrent: true,
    preview: nil
  )
  let whole = CollectionEntry(
    itemId: edition.item,
    title: "海岸",
    sourceTrackId: nil,
    track: nil,
    mediaVersionId: nil,
    trackCurrent: nil,
    preview: nil
  )
  let missing = CollectionEntry(
    itemId: ReaderID(),
    title: "已失效",
    sourceTrackId: ReaderID(),
    track: nil,
    mediaVersionId: ReaderID(),
    trackCurrent: false,
    preview: nil
  )
  let list = BookCollection(collectionId: ReaderID(), revision: 9, name: "睡前", items: [later, whole, early, missing])
  #expect(list.ordered.map(\.id) == [early.id, later.id, whole.id, missing.id])
  #expect(list.groups.count == 3)
  #expect(list.missing([early.id, CollectionMember(edition.item, track: edition.first), whole.id, later.id]).isEmpty)
  let order = LocalListOrder(list)
  let encoded = try Wire.encode(order)
  #expect(!String(decoding: encoded, as: UTF8.self).contains("海岸"))
  let rebuilt = try Wire.decode(LocalListOrder.self, from: encoded)
  let ready = try #require(rebuilt.licensed([copy]))
  #expect(ready.items.count == 3 && ready.items[0].id.trackId == old)
  #expect(ready.items[0].selection?.track.id == edition.first)
  let online = try await CollectionPlayback.prepare(list, offline: false)
  let local = try await CollectionPlayback.prepare(ready, offline: true)
  for plan in [online, local] {
    let middle = try #require(plan.index(for: later.id))
    #expect(middle == 1 && plan.requests.count == 3)
    #expect(plan.index(for: early.id) == 0 && plan.index(for: whole.id) == 2)
    #expect(plan.index(for: missing.id) == nil)
    #expect(plan.requests[middle - 1].selection?.track.id == edition.first)
    #expect(plan.requests[middle + 1].selection == nil)
  }
  #expect(online.requests.allSatisfy { $0.download == nil })
  #expect(local.requests.allSatisfy { $0.download == edition.version })
  #expect(rebuilt.licensed([]) == nil)
  copy.status = .revoked
  #expect(rebuilt.licensed([copy]) == nil)
  #expect(timeline.matchingTracks("1-2").count == 2)
  #expect(timeline.matchingTracks("2").map(\.id) == [edition.second])
  #expect(timeline.matchingTracks("下").map(\.id) == [edition.second])
  #expect(timeline.matchingTracks("2-1").isEmpty)
}

@Test func transferSpeedExcludesReusedFileBytesAndThrottlesUI() {
  let start = ContinuousClock.now
  var meter = TransferMeter(now: start)
  func update(_ time: Int, _ total: Int64, delta: Int64) -> Bool {
    meter.sample(.init(bytes: total, networkBytes: delta, track: 2), now: start.advanced(by: .milliseconds(time)))
  }
  #expect(update(0, 100_000, delta: 0))
  #expect(!update(150, 100_500, delta: 500))
  #expect(!update(450, 101_000, delta: 500))
  #expect(update(500, 101_500, delta: 500))
  #expect(meter.bytesPerSecond == 3_000 && meter.last?.bytes == 101_500)
  #expect(update(1100, 901_500, delta: 0))
  #expect(meter.bytesPerSecond == nil)
}

@Test @MainActor func transferPublishesProgressSeparatelyAndSavesThePauseCheckpoint() async throws {
  let example = try authorizedBook(Edition())
  let release = AsyncStream<Void>.makeStream()
  defer { release.continuation.finish() }
  let stub = Stub { request, count in
    let path = request.url?.path ?? ""
    if request.httpMethod == "DELETE" { return Response(204) }
    if path.hasSuffix("/download") { return Response(200, data: try Wire.encode(example.manifest)) }
    if path.hasSuffix("/\(example.book.id)") { return Response(200, data: try Wire.encode(example.book)) }
    let index = try #require(example.manifest.files.firstIndex { $0.url == path })
    if index == 1 && count == 2 { for await _ in release.stream { break } }
    let file = example.manifest.files[index]
    return Response(206, data: Data([UInt8(index + 1)]), etag: file.etag, contentRange: "bytes 0-0/1")
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  var copy = example
  copy.status = .incomplete
  copy.downloaded = 0
  try files.save(copy, as: copy.file)
  func open() throws -> Downloads {
    try Downloads(
      api: api,
      files: files,
      sessions: PlaybackSessions(api: api, files: files),
      progress: ProgressQueue(api: api, files: files)
    )
  }
  let manager = try open()
  // The app was stopped between the first file rename and the checkpoint.
  try await manager.audio.transfer(example.manifest, api: api) { _ in }
  let second = try await manager.audio.verifiedURL(example.manifest.files[1], version: copy.id)
  try FileManager.default.removeItem(at: second)
  manager.resume(copy.id)
  for _ in 0..<400 {
    if await stub.count(example.manifest.files[1].url) == 2 { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(manager.active == copy.id && manager.displayedBytes(copy) == 1)
  let live = try #require(manager.books[copy.id])
  #expect(live.downloaded == 1 && live.valid && live.selection?.ready == [1])
  let persisted: OfflineBook? = try files.load(copy.file)
  #expect(persisted?.downloaded == 0 && persisted?.selection == nil)
  let cursor = try Data(contentsOf: files.folder.appendingPathComponent(live.checkpointFile))
  #expect(cursor.count < 256)
  let cold = try open()
  let available = try #require(cold.books[copy.id])
  #expect(available.valid && available.selection?.ready == [1] && available.downloaded == 1)
  _ = try await cold.file(copy.id, track: copy.manifest.timeline.tracks[0])
  await #expect(throws: ReaderError.missingTrack) {
    try await cold.file(copy.id, track: copy.manifest.timeline.tracks[1])
  }
  let other = try authorizedBook(Edition())
  #expect(manager.displayedBytes(other) == other.total)
  manager.pause(copy.id)
  release.continuation.yield()
  await manager.shutdown()
  #expect(manager.active == nil && manager.transferBytes == nil)
  let restarted = try open()
  restarted.connectivity(false, permitsDownloads: true)
  let checkpoint = try #require(restarted.books[copy.id])
  #expect(checkpoint.status == .incomplete && checkpoint.downloaded == 1 && restarted.waiting.isEmpty)
  #expect(restarted.displayedBytes(checkpoint) == 1)
  #expect(checkpoint.transferId == nil && checkpoint.valid)
  #expect(!FileManager.default.fileExists(atPath: files.folder.appendingPathComponent(live.checkpointFile).path))
}

@Test @MainActor func queueOrderAndUserPausesSurviveAccountSwitch() async throws {
  let stub = Stub { _, _ in throw ReaderError.network }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let ids = try (0..<4).map { _ in
    var copy = try authorizedBook(Edition())
    copy.status = .incomplete
    copy.downloaded = 0
    try files.save(copy, as: copy.file)
    return copy.id
  }
  func open() throws -> Downloads {
    let manager = try Downloads(
      api: api,
      files: files,
      sessions: PlaybackSessions(api: api, files: files),
      progress: ProgressQueue(api: api, files: files)
    )
    manager.networkPolicy(wifiOnly: true, available: false)
    manager.connectivity(true, permitsDownloads: true)
    return manager
  }
  let first = try open()
  for id in ids { first.resume(id) }
  first.prioritize(ids[3])
  first.pause(ids[1])
  first.prioritize(ids[1])
  let order = [ids[3], ids[0], ids[2]]
  #expect(first.waiting == order)
  #expect(Array(first.ordered.prefix(3)).map(\.id) == order)
  await first.shutdown()
  let second = try open()
  #expect(second.waiting == order && second.active == nil)
  second.resumeAll()
  second.resumeAll()
  #expect(second.waiting == order + [ids[1]])
  second.pauseAll()
  await second.shutdown()
  let third = try open()
  #expect(third.waiting.isEmpty && third.books.count == 4)
  #expect(await stub.all().isEmpty)
}

@Test(arguments: ["download", "skip-settings", "progress"])
@MainActor func oldResponsesNeverRestoreRevokedLocalAudio(endpoint: String) async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
  let denied: BookDetail = try Wire.decode(from: edition.detail)
  let start = AsyncStream<Void>.makeStream()
  let release = AsyncStream<Void>.makeStream()
  let stub = Stub { request, _ in
    let route = request.url?.lastPathComponent
    if route == endpoint {
      start.continuation.yield()
      for await _ in release.stream { break }
    }
    switch route {
    case "download": return Response(200, data: try Wire.encode(copy.manifest))
    case "skip-settings":
      return Response(
        200,
        data: try Wire.encode(SkipSettings(itemId: edition.item, revision: 4, introSeconds: 12, outroSeconds: 3))
      )
    case "progress":
      return Response(200, data: try Wire.encode(ReadingProgress(itemId: edition.item, revision: 3, position: nil)))
    default: return Response(200, data: try Wire.encode(copy.book))
    }
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  try files.save(copy, as: copy.file)
  func open() throws -> Downloads {
    try Downloads(
      api: api,
      files: files,
      sessions: PlaybackSessions(api: api, files: files),
      progress: ProgressQueue(api: api, files: files)
    )
  }
  let downloads = try open()
  let pending = Task { try await downloads.start(copy.id) }
  for await _ in start.stream { break }
  downloads.observePermissions(denied)
  release.continuation.yield()
  await #expect(throws: ReaderError.downloadDenied) { try await pending.value }
  let reopened = try open()
  reopened.connectivity(false, permitsDownloads: true)
  #expect(reopened.books[copy.id]?.status == .revoked)
  await #expect(throws: ReaderError.downloadDenied) { try await reopened.start(copy.id) }
}

@Test @MainActor func preloadingBrokenAudioDoesNotCutOffTheCurrentFile() async throws {
  let edition = Edition()
  let copy = try authorizedBook(edition)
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
  try await downloads.audio.transfer(copy.manifest, api: api) { _ in }
  downloads.connectivity(false, permitsDownloads: true)
  let damagedFile = try await downloads.audio.verifiedURL(copy.manifest.files[1], version: copy.id)
  try FileManager.default.removeItem(at: damagedFile)
  let output = OutputStub()
  let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
  player.networkAvailable = false
  player.play(PlayRequest(edition.item, title: "海岸", download: copy.id))
  await player.operation?.value
  output.tick(54_000)
  await player.prefetch?.value
  output.tick(59_000)
  #expect(player.state == .playing && player.positionMs == 59_000)
  #expect(downloads.books[copy.id]?.valid == true && output.upcoming == nil)
  output.tick(60_000)
  await player.operation?.value
  #expect(player.state == .failed(ReaderError.message(ReaderError.damagedAudio)))
  #expect(downloads.books[copy.id]?.status == .damaged)
  await player.shutDown()
}

@Test @MainActor func aSlowSiteProbeCanOpenValidDownloadsWithoutConsumingLogin() async throws {
  let local = try authorizedBook(Edition())
  let login = try Credentials(Fixture.auth(), origin: Fixture.origin)
  let store = MemoryStore()
  let vault = AccountVault(store: store)
  try vault.signedIn(login.saved, username: "sample", keep: true)
  let stub = Stub { request, _ in
    #expect(request.url?.path == "/api/v1/site")
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    try await Task.sleep(for: .seconds(30))
    throw ReaderError.network
  }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(ReaderID().description)
  defer { try? FileManager.default.removeItem(at: root) }
  let files = try DeviceFiles(identity: login.identity, root: root)
  try files.save(local, as: local.file)
  let rules = Data(#"{"name":"旧站点","setup_required":false,"maintenance":false,"web_playback":true}"#.utf8)
  try files.save(Wire.decode(SiteRules.self, from: rules), as: "site.json")
  let site = Site(origin: Fixture.origin, store: store, transport: stub)
  let offline = try await RestorePlan.load(site: site, saved: login.saved, reachable: false, root: root)
  #expect(offline.local && offline.inventory.books[local.id]?.valid == true)
  #expect(await stub.all().isEmpty)
  let slow = try await RestorePlan.load(
    site: site,
    saved: login.saved,
    reachable: true,
    root: root,
    grace: .milliseconds(50)
  )
  #expect(slow.local && slow.rules.name == "旧站点")
  #expect(try vault.current()?.refresh == login.saved.refresh)
  let other = ReaderIdentity(origin: Fixture.origin, userId: ReaderID(), deviceId: Fixture.device)
  let unrelated = try DeviceFiles(identity: other, root: root)
  let api = try Fixture.client(stub)
  #expect(throws: ReaderError.invalidSession) {
    _ = try Downloads(
      api: api,
      files: unrelated,
      sessions: PlaybackSessions(api: api, files: unrelated),
      progress: ProgressQueue(api: api, files: unrelated),
      inventory: slow.inventory
    )
  }
  let restricted = Site(origin: Fixture.origin, store: store, transport: Stub { _, _ in Response(403) })
  await #expect(throws: ReaderError.server(403, "")) {
    try await RestorePlan.load(site: restricted, saved: login.saved, reachable: true, root: root)
  }
  let available = Site(origin: Fixture.origin, store: store, transport: Stub { _, _ in Response(200, data: rules) })
  let fresh = try await RestorePlan.load(site: available, saved: login.saved, reachable: true, root: root)
  #expect(!fresh.local && fresh.inventory.books.count == 1)
  var revoked = local
  revoked.status = .revoked
  try files.save(revoked, as: local.file)
  await #expect(throws: ReaderError.network) {
    try await RestorePlan.load(site: site, saved: login.saved, reachable: false, root: root)
  }
}

@Test(arguments: ["active", "laterLocalEdit", "differentLease", "differentVersion", "branch"])
@MainActor func resolutionFromAnotherDeviceUpdatesOnlyItsOriginalOfflineCursor(scenario: String) async throws {
  let edition = Edition()
  let lease = try edition.grant()
  var copy = try authorizedBook(edition)
  copy.sync = lease
  let layout = copy.manifest.timeline
  let local = layout.position(at: 9_500)
  let target = layout.position(at: 91_300)
  let conflict = ReaderID()
  var branch = ProgressBranch(lease: lease, title: copy.book.title, offline: true)
  try branch.append(.pause, position: local, listenedMs: nil)
  let (batch, body) = try branch.prepare(limit: 10)
  let pending: Receipt = try Wire.decode(from: Edition.receipt(body, conflict: conflict).data)
  try branch.accept(pending, submitted: batch, bytes: body)
  if scenario == "differentLease" { copy.sync = nil }
  let api = try Fixture.client(Stub { _, _ in throw ReaderError.network })
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  try files.save(branch, as: branch.file)
  try files.save(copy, as: copy.file)
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  progress.connected = false
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  downloads.connectivity(false, permitsDownloads: true)
  try downloads.savePosition(local, synced: scenario != "laterLocalEdit")
  let player = ReaderPlayer(
    api: api,
    sessions: sessions,
    progress: progress,
    output: OutputStub(),
    downloads: downloads
  )
  player.restoreQueue(from: files)
  if scenario == "active" || scenario == "branch" {
    player.current = PlayRequest(edition.item, title: copy.book.title, download: copy.id)
    player.offline = try await downloads.start(copy.id)
    player.timeline = layout
    player.book = copy.book
    player.positionMs = 9_500
    player.state = .playing
    player.wantsPlayback = true
    player.record(.play)
  }
  let remote = scenario == "differentVersion" ? try Edition().grant().startPosition : target
  let resolution = Resolution(
    conflictId: conflict,
    state: .resolved,
    nextBaseRevision: 15,
    branchMode: scenario == "branch" ? .progress : .historyOnly,
    choice: scenario == "branch" ? .branch : .current,
    progress: ReadingProgress(itemId: edition.item, revision: 15, position: remote)
  )
  try progress.apply(resolution, branch: branch.id)
  if scenario == "active" { #expect(!player.hasSession && !player.wantsPlayback && player.savedQueue != nil) }
  if scenario == "branch" { #expect(player.hasSession && player.wantsPlayback) }
  await player.shutDown()
  let reopened = try Downloads(
    api: api,
    files: files,
    sessions: sessions,
    progress: ProgressQueue(api: api, files: files)
  )
  reopened.connectivity(false, permitsDownloads: true)
  let next = try await reopened.start(copy.id)
  #expect(next.position == (scenario == "active" ? target : local))
  #expect(reopened.positions[copy.id]?.localOnly == (scenario == "laterLocalEdit"))
  if scenario == "active" { #expect(next.sync == nil) }
}

@Test @MainActor func downloadSortPreservesTransferPriorityAndOriginalDate() async throws {
  let item = Edition()
  var saved = try authorizedBook(item)
  let now = Date()
  saved.checkedAt = now.addingTimeInterval(-3_600)
  let detail = try Wire.encode(saved.book)
  let manifest = try Wire.encode(saved.manifest)
  let stub = Stub { request, _ in
    if request.url?.path.hasSuffix("/download") == true { return Response(200, data: manifest) }
    return Response(200, data: detail)
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  let suite = ReaderID().description
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
    defaults.removePersistentDomain(forName: suite)
  }
  var later = try authorizedBook(Edition())
  later.checkedAt = now
  later.book = try Wire.decode(
    from: Data(
      String(decoding: Wire.encode(later.book), as: UTF8.self)
        .replacingOccurrences(of: "海岸", with: "001").utf8
    )
  )
  later.manifest = DownloadManifest(
    itemId: later.book.id,
    mediaVersionId: later.id,
    timeline: later.manifest.timeline,
    offlineValidUntil: now.addingTimeInterval(4 * 86_400),
    files: later.manifest.files
  )
  var waiting = try authorizedBook(Edition())
  waiting.status = .incomplete
  waiting.downloaded = 1
  for copy in [later, saved, waiting] { try files.save(copy, as: copy.file) }
  let downloads = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  downloads.networkPolicy(wifiOnly: true, available: false)
  #expect(!later.needsCheck(now: now))
  #expect(later.needsCheck(now: now.addingTimeInterval(86_400)))
  #expect(saved.needsCheck(now: now))
  #expect(downloads.ordered(by: .expiry).map(\.id) == [saved.id, later.id, waiting.id])
  #expect(downloads.ordered(by: .size).last?.id == waiting.id)
  #expect(downloads.ordered(by: .title).first?.id == later.id)
  #expect(downloads.ordered.downloadedBytes == 5)
  #expect(downloads.books[saved.id]?.addedAt == nil)
  try await downloads.renew(saved.id, reserve: false)
  #expect(downloads.books[saved.id]?.addedAt != nil)
  downloads.resume(waiting.id)
  for mode in DownloadSort.allCases { #expect(downloads.ordered(by: mode).first?.id == waiting.id) }
  #expect(downloads.ordered.map(\.id) == [waiting.id, later.id, saved.id])
  let settings = ReaderSettings(scope: "first", store: defaults)
  settings.downloadSort = .size
  #expect(ReaderSettings(scope: "first", store: defaults).downloadSort == .size)
  #expect(ReaderSettings(scope: "other", store: defaults).downloadSort == .recent)
  await downloads.shutdown()
}

@Test @MainActor func storageCleanupRechecksPlayingQueuedAndRenewedBooks() async throws {
  let copies = try (0..<4).map { _ in try authorizedBook(Edition()) }
  let changed = copies[2]
  let api = try Fixture.client(
    Stub { request, _ in
      if request.url?.path.hasSuffix("/download") == true {
        return Response(200, data: try Wire.encode(changed.manifest))
      }
      return Response(200, data: try Wire.encode(changed.book))
    }
  )
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  for (index, var value) in copies.enumerated() {
    value.checkedAt = Date().addingTimeInterval(-100)
    if index == 1 { value.status = .incomplete }
    try files.save(value, as: value.file)
  }
  let sessions = try PlaybackSessions(api: api, files: files)
  let progress = try ProgressQueue(api: api, files: files)
  let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
  downloads.networkPolicy(wifiOnly: true, available: false)
  let player = ReaderPlayer(
    api: api,
    sessions: sessions,
    progress: progress,
    output: OutputStub(),
    downloads: downloads
  )
  let snapshot = downloads.ordered
  #expect(snapshot.count == 4)
  player.current = PlayRequest(copies[0].book.id, title: "当前书", download: copies[0].id)
  downloads.resume(copies[1].id)
  try await downloads.renew(changed.id, reserve: false)
  let work = DownloadBatch()
  await work.run(.remove, copies: snapshot, downloads: downloads, player: player)
  #expect(!work.running && work.succeeded == 1 && work.handled == 4 && work.bytes == 2)
  #expect(work.issues.count == 3 && downloads.books.count == 3)
  #expect(downloads.books[copies[3].id] == nil)
  #expect(downloads.waiting == [copies[1].id] && player.current?.download == copies[0].id)
  let other = DownloadBatch()
  other.stop()
  await other.run(.remove, copies: downloads.ordered, downloads: downloads, player: player)
  #expect(other.handled == 0 && downloads.books.count == 3)
  await downloads.shutdown()
  await player.shutDown()
}

@Test(arguments: [
  ReaderError.network, .server(502, ""), .server(504, ""), .server(403, "FORBIDDEN"),
  .server(503, "SITE_MAINTENANCE"), .server(504, "ACCESS_DENIED"), .loginRequired,
  .invalidSession, .invalidResponse, .explanation("站点证书未通过验证"),
])
@MainActor func outageFallbackRequiresAnUnexpiredLocalGrant(error: ReaderError) async throws {
  let login = try Credentials(Fixture.auth(), origin: Fixture.origin)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(ReaderID().description)
  defer { try? FileManager.default.removeItem(at: root) }
  let files = try DeviceFiles(identity: login.identity, root: root)
  let copy = try authorizedBook(Edition())
  try files.save(copy, as: copy.file)
  let rules = Data(#"{"name":"原站点","setup_required":false,"maintenance":false,"web_playback":true}"#.utf8)
  try files.save(Wire.decode(SiteRules.self, from: rules), as: "site.json")
  let stub = Stub { _, _ in throw error }
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let api = ReaderAPI(site: site, tokens: login, remember: false)
  let downloads = try Downloads(
    api: api,
    files: files,
    sessions: PlaybackSessions(api: api, files: files),
    progress: ProgressQueue(api: api, files: files)
  )
  let outage = [ReaderError.network, .server(502, ""), .server(504, "")].contains(error)
  if outage {
    let restored = try await RestorePlan.load(site: site, saved: login.saved, reachable: true, root: root)
    #expect(restored.local && restored.rules.name == "原站点")
    let result = try await downloads.start(copy.id)
    #expect(result.version == copy.id && result.expires > Date())
    var expired = copy
    expired.checkedAt = Date().addingTimeInterval(-31 * 86400)
    try files.save(expired, as: copy.file)
    let cold = try Downloads(
      api: api,
      files: files,
      sessions: PlaybackSessions(api: api, files: files),
      progress: ProgressQueue(api: api, files: files)
    )
    await #expect(throws: error) {
      try await RestorePlan.load(site: site, saved: login.saved, reachable: true, root: root)
    }
    await #expect(throws: ReaderError.offlineExpired) { try await cold.start(copy.id) }
    await cold.shutdown()
  } else {
    await #expect(throws: error) {
      try await RestorePlan.load(site: site, saved: login.saved, reachable: true, root: root)
    }
    await #expect(throws: error) { try await downloads.start(copy.id) }
  }
  #expect(await stub.count("/api/v1/auth/refresh") == 0)
  await downloads.shutdown()
}
