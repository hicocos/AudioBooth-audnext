#if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
import Foundation
import MediaPlayer

/// Runs in the isolated simulator build only. Exercise the app's AVFoundation
/// adapter with synthetic PCM buffers, never with a reader's library or a network.
@MainActor
final class SimulatorMediaCheck {
  private let output: AudioPlayer
  private let covers: CoverStore
  private let cover: Cover?
  private weak var reader: ReaderPlayer?
  private let directory = FileManager.default.temporaryDirectory
  private var failure: String?
  private var active: ReaderID?
  private var ended: ReaderID?
  private var processed = false
  private var latest: Int64 = 0
  private var step = "start"
  private var report: [String] = []

  init(covers: CoverStore, cover: Cover?) {
    self.covers = covers
    self.cover = cover
    output = AudioPlayer(covers: covers)
    output.event = { [weak self] id, event in
      guard let self else { return }
      switch event {
      case .playing: active = id
      case .time(let ms): if active == id { latest = ms }
      case .processing(.available): processed = true
      case .ended: ended = id
      case .failed(let error): failure = String(describing: error)
      default: break
      }
    }
    output.control = { [weak self] control in
      if case .audioUnavailable = control { self?.failure = "audio session unavailable" }
    }
  }

  func run(_ site: Site, login: Response) async {
    let result = directory.appendingPathComponent("audnext-media-check.txt")
    let url = directory.appendingPathComponent("test-silence.wav")
    defer {
      output.stop()
      try? FileManager.default.removeItem(at: url)
      try? report.joined(separator: "\n").write(to: result, atomically: true, encoding: .utf8)
    }
    do {
      try Self.silence().write(to: url)
      let first = ReaderID()
      output.setMetering(true)
      output.setEffects(.clear, fast: false)
      try output.load(.file(url), at: 1_000, id: first)
      try output.play(rate: 1.0)
      try await wait("playing") { active == first && latest > 1_250 }
      try await wait("processing") { processed }
      try await wait("silent meter") { output.audioLevel == 0 }
      output.setMetering(false)
      guard output.audioLevel == nil else { throw ReaderError.invalidResponse }
      output.pause()
      let paused = output.mediaMs ?? 0
      try await Task.sleep(for: .milliseconds(240))
      step = "pause"
      guard paused > 1_000, let still = output.mediaMs, abs(still - paused) < 80 else {
        throw ReaderError.unavailable
      }
      report.append("pause \(paused) ms")
      let second = ReaderID()
      step = "seek"
      guard output.seekInItem(to: 3_000, id: second) else { throw ReaderError.unavailable }
      output.limitPlayback(to: 4_500)
      let third = ReaderID()
      step = "stage"
      guard output.stage(.file(url), id: third) else { throw ReaderError.unavailable }
      try output.play(rate: 1.5)
      try await wait("seek and resume") { active == second && latest >= 3_000 }
      try await wait("ended") { ended == second }
      step = "boundary"
      guard let stop = output.mediaMs, abs(stop - 4_500) < 80 else { throw ReaderError.unavailable }
      report.append("boundary \(stop) ms")
      step = "advance"
      guard output.advance(to: third) else { throw ReaderError.unavailable }
      latest = 0
      try output.play(rate: 1)
      try await wait("staged track") { active == third && latest > 125 }
      output.stop()
      try await checkMeter()
      try await readOffline(site, login: login)
      report.append("PASS")
    } catch {
      report.append("FAIL \(step) \(failure ?? error.localizedDescription) at \(output.mediaMs ?? -1) ms")
    }
  }

  /// A silence-only check could pass even with a permanently flat meter.
  /// Check an actual level in original sound mode, then seek into silence.
  private func checkMeter() async throws {
    let url = directory.appendingPathComponent("test-meter.wav")
    defer {
      output.stop()
      output.setMetering(false)
      output.setGain(1)
      try? FileManager.default.removeItem(at: url)
    }
    var data = Self.silence()
    var seed: UInt32 = 17
    // Six seconds of low-level, repeatable test noise, followed by silence.
    for index in 0..<(6 * 44_100) {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      let sample = Int16(seed >> 20) - 2_048
      data[44 + index * 2] = UInt8(truncatingIfNeeded: sample)
      data[45 + index * 2] = UInt8(truncatingIfNeeded: sample >> 8)
    }
    try data.write(to: url)
    let noise = ReaderID()
    output.setEffects(.original, fast: false)
    output.setGain(0.1)
    output.setMetering(true)
    try output.load(.file(url), at: 500, id: noise)
    try output.play(rate: 1)
    try await wait("original meter") {
      guard active == noise, let rms = output.audioLevel else { return false }
      return rms > 0.0001 && rms < 0.01
    }
    output.pause()
    guard output.audioLevel == nil else { throw ReaderError.invalidResponse }
    let silent = ReaderID()
    guard output.seekInItem(to: 8_000, id: silent) else { throw ReaderError.unavailable }
    try output.play(rate: 1)
    try await wait("silent meter after seek") { active == silent && output.audioLevel == 0 }
  }

  private func wait(_ label: String, until complete: () -> Bool) async throws {
    step = label
    for _ in 0..<200 {
      if failure != nil { throw ReaderError.unavailable }
      if complete() { report.append("\(label) \(reader?.positionMs ?? output.mediaMs ?? latest) ms"); return }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw ReaderError.unavailable
  }

  private struct Ranges: Transport {
    let audio: Data
    let tag: String
    let urls: Set<String>
    func send(_ request: URLRequest) async throws -> Response {
      guard let path = request.url?.path, urls.contains(path), request.httpMethod == "GET",
        request.value(forHTTPHeaderField: "If-Range") == tag,
        let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes=")
      else {
        throw ReaderError.invalidResponse
      }
      let parts = range.dropFirst(6).split(separator: "-")
      guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]),
        start >= 0, end >= start, end < audio.count
      else { throw ReaderError.invalidResponse }
      return Response(
        206,
        data: audio.subdata(in: start..<(end + 1)),
        etag: tag,
        contentRange: "bytes \(start)-\(end)/\(audio.count)"
      )
    }
  }

  /// Exercise actual AVQueuePlayer callbacks all the way through ReaderPlayer
  /// and the offline store. The in-memory server can only return silent PCM
  /// for the two generated download paths. There is no external connection.
  private func readOffline(_ preview: Site, login: Response) async throws {
    step = "local download"
    let bytes = Self.silence()
    let hash = Wire.digest(bytes)
    let tag = "\"\(hash)\""
    guard let cover else { throw ReaderError.invalidResponse }
    _ = try await covers.image(cover, size: 120)
    let version = cover.mediaVersionId
    let tracks = [
      Track(trackId: ReaderID(), ordinal: 1, offsetMs: 0, durationMs: 12_000, label: "第一轨"),
      Track(trackId: ReaderID(), ordinal: 2, offsetMs: 12_000, durationMs: 12_000, label: "第二轨"),
    ]
    let timeline = try Timeline(
      mediaVersionId: version,
      durationMs: 24_000,
      tracks: tracks,
      chapters: [
        Chapter(chapterId: ReaderID(), title: "开头", startMs: 0, endMs: 4_500),
        Chapter(chapterId: ReaderID(), title: "同轨第二章", startMs: 4_500, endMs: 12_000),
        Chapter(chapterId: ReaderID(), title: "第二轨", startMs: 12_000, endMs: 24_000),
      ]
    )
    let book = BookDetail(
      itemId: ReaderID(),
      libraryId: nil,
      bibliography: nil,
      title: "静音测试",
      availability: "available",
      mediaVersionId: version,
      durationMs: timeline.durationMs,
      cover: cover,
      authors: [],
      narrators: [],
      series: [],
      tags: [],
      description: nil,
      favorite: false,
      permissions: .init(play: true, download: true),
      timeline: timeline
    )
    let entries = tracks.map { track in
      let resource = ReaderID()
      return DownloadFile(
        resourceId: resource,
        trackIds: [track.id],
        url: "/api/v1/media/\(version)/downloads/\(resource)",
        contentType: "audio/wav",
        lengthBytes: Int64(bytes.count),
        etag: tag,
        sha256: hash
      )
    }
    let manifest = DownloadManifest(
      itemId: book.id,
      mediaVersionId: version,
      timeline: timeline,
      offlineValidUntil: Date.now.addingTimeInterval(3600),
      files: entries
    )
    let transport = Ranges(audio: bytes, tag: tag, urls: Set(entries.map(\.url)))
    let site = Site(origin: preview.origin, store: preview.store, transport: transport)
    let api = ReaderAPI(site: site, tokens: try Credentials(login, origin: site.origin), remember: false)
    let root = directory.appendingPathComponent("sample-\(version)", isDirectory: true)
    let suite = "preview-\(version)"
    guard let store = UserDefaults(suiteName: suite) else { throw ReaderError.storage }
    defer {
      store.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    let files = try DeviceFiles(identity: api.identity, root: root)
    let total = try manifest.validate(for: book)
    try await AudioFiles(files).transfer(manifest, api: api) { _ in }
    let copy = OfflineBook(
      book: book,
      manifest: manifest,
      checkedAt: .now,
      status: .ready,
      downloaded: total,
      total: total
    )
    try files.save(copy, as: copy.file)
    report.append("verified local audio \(total) bytes")

    let sessions = try PlaybackSessions(api: api, files: files)
    let progress = try ProgressQueue(api: api, files: files)
    let downloads = try Downloads(api: api, files: files, sessions: sessions, progress: progress)
    downloads.connectivity(false, permitsDownloads: true)
    progress.connected = false
    await api.setConnectivity(false)
    let player = ReaderPlayer(api: api, sessions: sessions, progress: progress, output: output, downloads: downloads)
    reader = player
    let onEvent = output.event
    var recent: [String] = []
    output.event = { [weak player] id, event in
      let current = player?.outputId == id
      onEvent?(id, event)
      guard let player else { return }
      recent.append(
        "\(current ? "active" : "old") \(event) -> \(player.state), \(player.positionMs) ms, pass \(player.loop?.pass ?? 0)"
      )
      if recent.count > 24 { recent.removeFirst() }
    }
    var passed = false
    defer {
      if !passed {
        report.append(contentsOf: recent)
        report.append("reader \(player.state), \(player.positionMs) ms, pass \(player.loop?.pass ?? 0)")
      }
      output.event = onEvent
    }
    player.settings = ReaderSettings(scope: suite, store: store)
    let marks = try BookmarkOutbox(api: api, files: files, downloads: downloads)
    player.settings?.systemBookmarks = true
    player.addSystemBookmark = { [weak player] in
      guard let player else { return }
      _ = try? marks.quick(book: book, point: timeline.position(at: player.displayedMs))
    }
    player.networkAvailable = false
    player.journal = ListeningJournal(files: files)
    player.restoreQueue(from: files)
    player.play(PlayRequest(book.id, title: book.title, position: timeline.position(at: 1_700), download: version))
    await player.operation?.value
    step = "system thumbnail"
    let bookmark = MPRemoteCommandCenter.shared().bookmarkCommand
    guard output.hasSimulatorArtwork, bookmark.isEnabled,
      let firstBookmark = player.systemBookmarkTarget
    else { throw ReaderError.invalidResponse }
    player.privateLockScreen = true
    _ = try await covers.image(cover, size: 480)
    player.handle(.bookmark(firstBookmark))
    guard !output.hasSimulatorArtwork, !bookmark.isEnabled, marks.pending.isEmpty else {
      throw ReaderError.invalidResponse
    }
    player.privateLockScreen = false
    try await wait("artwork restored after privacy") { output.hasSimulatorArtwork }
    player.setSleep(chapters: 1)
    try await wait("offline initial playback") { player.state == .playing && player.positionMs >= 1800 }
    try await wait("offline chapter sleep") { player.state == .paused && player.resumeAtChapter }
    guard player.positionMs == 4_500, player.chapter?.id == timeline.sections[0].id,
      downloads.positions[version]?.position.bookMs == 4_500, player.bedtime?.stop == 4_500
    else { throw ReaderError.progress }
    report.append("reader sleep and local position 4500 ms")
    player.resume()
    try await wait("resume at second chapter") {
      player.state == .playing && player.chapter?.id == timeline.sections[1].id
    }
    player.setSpeed(2)
    guard let scope = player.repeatScope else { throw ReaderError.unavailable }
    try player.startLoop(from: 5_000, to: 7_250, count: 2, for: scope)
    try await wait("second loop pass") { player.loop?.pass == 2 && player.state == .playing }
    try await wait("loop continues at end") { player.loop == nil && player.positionMs >= 7_250 }
    player.seek(10_000)
    try await wait("second offline track") {
      player.state == .playing && player.positionMs > 12_000 && player.track?.id == tracks[1].id
    }
    player.setSpeed(1)
    player.handle(.interrupt)
    let interruptedAt = player.positionMs
    player.handle(.interruptionEnded(resume: true))
    try await wait("permitted interruption resume") { player.state == .playing && player.positionMs > interruptedAt }
    player.handle(.interrupt)
    player.handle(.unplug)
    player.handle(.interruptionEnded(resume: true))
    guard player.state == .paused, !player.wantsPlayback, player.positionMs >= 12_000 else {
      throw ReaderError.progress
    }
    let position = player.positionMs
    player.settings?.backOverride = 5_000
    player.settings?.remoteSkips = true
    player.handle(.previous)
    await player.operation?.value
    guard let back = player.returnPoint, player.positionMs == position - 5_000, player.state == .paused else {
      throw ReaderError.progress
    }
    player.undoSeek(back)
    await player.operation?.value
    guard player.state == .paused, player.positionMs == position, !player.wantsPlayback else {
      throw ReaderError.progress
    }
    step = "system bookmark"
    guard let nextBookmark = player.systemBookmarkTarget, firstBookmark != nextBookmark, bookmark.isEnabled
    else { throw ReaderError.progress }
    player.handle(.bookmark(firstBookmark))
    guard marks.pending.isEmpty else { throw ReaderError.progress }
    player.handle(.bookmark(nextBookmark))
    player.handle(.bookmark(nextBookmark))
    guard marks.pending.count == 1, marks.pending.first?.point.bookMs == position else { throw ReaderError.progress }
    report.append("remote skip, undo and quick bookmark at \(position) ms")
    report.append("unplug protected, persisted \(position) ms")
    // Queue overlapping seeks on the same item, then jump between files.
    // AVFoundation must only report the final destination while paused.
    for ms: Int64 in [13_000, 18_375, 14_004, 21_000, 15_321] { player.userSeek(ms) }
    try await wait("rapid seek to 15321") {
      player.state == .paused && player.positionMs == 15_321 && abs((output.mediaMs ?? -1) - 3_321) < 60
    }
    for ms: Int64 in [1_236, 20_100, 7_456] { player.userSeek(ms) }
    try await wait("rapid cross-file seek to 7456") {
      player.state == .paused && player.positionMs == 7_456 && abs((output.mediaMs ?? -1) - 7_456) < 60
    }
    player.handle(.mediaServicesReset)
    guard player.state == .paused, !player.wantsPlayback, player.outputId == nil else { throw ReaderError.progress }
    player.handle(.play)
    try await wait("manual resume after service reset") { player.state == .playing && player.positionMs > 7_456 }
    guard let stale = player.outputId else { throw ReaderError.progress }
    let before = player.positionMs
    player.setSleep(minutes: 15)
    let plan = player.sleep
    // Inject the stall event at the adapter boundary, then require actual
    // AVQueuePlayer time on the replacement item without any new request.
    player.receive(.failed(.transport), id: stale)
    player.receive(.ended, id: stale)
    try await wait("local retry with original clock") {
      player.outputId != stale && player.state == .playing && player.positionMs > before
    }
    guard player.sleep == plan, player.track?.id == tracks[0].id else { throw ReaderError.progress }
    player.pause()
    let pausedAt = player.positionMs
    await player.shutDown()
    let resume: LocalResume? = try files.load(copy.resumeFile)
    guard resume?.position.bookMs == pausedAt, !bookmark.isEnabled else { throw ReaderError.progress }
    report.append("shutdown saved \(pausedAt) ms")
    passed = true
  }

  private static func silence() -> Data {
    let count: UInt32 = 44_100 * 2 * 12
    var data = Data("RIFF".utf8)
    func append<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    append(count + 36)
    data.append(contentsOf: "WAVEfmt ".utf8)
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(UInt32(44_100))
    append(UInt32(88_200))
    append(UInt16(2))
    append(UInt16(16))
    data.append(contentsOf: "data".utf8)
    append(count)
    data.append(Data(count: Int(count)))
    return data
  }
}
#endif
