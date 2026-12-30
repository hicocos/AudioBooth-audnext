import Foundation

/// Display-only data. A cached card cannot authorize playback, choose a resume
/// point, or carry a previous account's favorite or progress state.
struct HomePreview: Codable, Sendable {
  let library: ReaderID?
  let savedAt: Date
  let counts: LibraryHome.Counts
  let recentlyAdded: [BookSummary]

  init(_ home: LibraryHome, library: ReaderID?, now: Date = Date()) {
    self.library = library
    savedAt = now
    counts = home.counts
    recentlyAdded = home.recentlyAdded.prefix(12).map {
      BookSummary(
        itemId: $0.id,
        title: $0.title,
        availability: "preview",
        mediaVersionId: $0.mediaVersionId,
        durationMs: $0.durationMs,
        cover: $0.cover,
        card: nil,
        authors: $0.authors
      )
    }
  }

  var display: LibraryHome { LibraryHome(counts: counts, recentlyAdded: recentlyAdded, continueSeries: []) }
}

/// Purgeable, device-scoped cache. Timestamps are part of the filenames so
/// eviction doesn't depend on reading file creation or access timestamps.
actor LibraryCache {
  private let folder: URL
  private var loaded = false
  private var records: [String: Record] = [:]
  private let manager = FileManager.default
  private var stopped = false
  private var albumReads: [ReaderID: ReaderID] = [:]
  private var memory: [String: AlbumSnapshot] = [:]
  private var cards: [String: CachedAlbum] = [:]
  private var recent: [String] = []
  private static let albumLimit = 4 * 1024 * 1024
  private static let rowLimit = 16_000

  private struct Record {
    let url: URL
    let date: Date
    let size: Int
  }

  init(identity: ReaderIdentity, root: URL? = nil) {
    let base =
      root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    folder = base.appendingPathComponent("Audnext", isDirectory: true)
      .appendingPathComponent(identity.deviceKey, isDirectory: true)
  }

  private func populate() {
    guard !loaded, !stopped else { return }
    loaded = true
    guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else {
      return
    }
    for file in files {
      let parts = file.lastPathComponent.split(separator: ".")
      guard parts.count == 2, let time = Double(parts[1]), time.isFinite,
        let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
      else { continue }
      let key = String(parts[0])
      let date = Date(timeIntervalSince1970: time / 1000)
      if let old = records[key], old.date > date {
        try? manager.removeItem(at: file)
      } else {
        remove(key)
        records[key] = Record(url: file, date: date, size: size)
      }
    }
    trim()
  }

  private func remove(_ key: String) {
    cards[key] = nil
    if memory.removeValue(forKey: key) != nil { recent.removeAll { $0 == key } }
    if let record = records.removeValue(forKey: key) { try? manager.removeItem(at: record.url) }
  }

  private func trim() {
    var space = 48 * 1024 * 1024
    var albumSpace = 16 * 1024 * 1024
    var albums = 24
    var homes = 6
    var covers = 240
    for (key, record) in records.sorted(by: { $0.value.date > $1.value.date }) {
      let home = key.hasPrefix("home-")
      let age = Date().timeIntervalSince(record.date)
      if key.hasPrefix("detail-") {
        guard (0..<AlbumSnapshot.lifetime).contains(age), albums > 0,
          (1...Self.albumLimit).contains(record.size), record.size <= albumSpace
        else { remove(key); continue }
        albums -= 1
        albumSpace -= record.size
        continue
      }
      guard age >= 0 && age < (home ? 12 * 3600 : 7 * 86_400),
        home ? homes > 0 : covers > 0 && record.size <= space
      else { remove(key); continue }
      if home { homes -= 1 } else { covers -= 1; space -= record.size }
    }
  }

  private func read(_ key: String, maximum: Int, seconds: TimeInterval) -> Data? {
    populate()
    guard !stopped, let record = records[key] else { return nil }
    guard record.size > 0 && record.size <= maximum, (0..<seconds).contains(Date().timeIntervalSince(record.date)),
      let data = try? Data(contentsOf: record.url), data.count == record.size
    else { remove(key); return nil }
    return data
  }

  @discardableResult
  private func save(_ data: Data, key: String) -> Bool {
    guard !stopped && !Task.isCancelled else { return false }
    populate()
    let date = Date()
    let target = folder.appendingPathComponent(key + "." + String(Int64(date.timeIntervalSince1970 * 1000)))
    do {
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      var options: Data.WritingOptions = [.atomic]
      #if os(iOS)
      options.insert(.completeFileProtectionUntilFirstUserAuthentication)
      #endif
      try data.write(to: target, options: options)
      if records[key]?.url != target { remove(key) }
      records[key] = Record(url: target, date: date, size: data.count)
      trim()
      return records[key] != nil
    } catch { return false }
  }

  private func homeKey(_ library: ReaderID?) -> String { "home-" + (library?.description ?? "all") }

  func preview(_ library: ReaderID?) -> HomePreview? {
    let key = homeKey(library)
    guard let data = read(key, maximum: 256 * 1024, seconds: 12 * 3600),
      let snapshot = try? Wire.decode(HomePreview.self, from: data), snapshot.library == library,
      (0..<(12 * 3600.0)).contains(Date().timeIntervalSince(snapshot.savedAt)),
      snapshot.recentlyAdded.allSatisfy({ $0.card == nil && $0.availability == "preview" })
    else {
      remove(key)
      return nil
    }
    // The launch preview reads the array directly, before ReaderLibrary
    // exists. Normalize it too when opening caches from older releases.
    return HomePreview(snapshot.display, library: library, now: snapshot.savedAt)
  }

  func store(_ snapshot: HomePreview) {
    guard let data = try? Wire.encode(snapshot), data.count <= 256 * 1024 else { return }
    save(data, key: homeKey(snapshot.library))
  }

  private func key(_ cover: Cover, _ size: Int) -> String {
    "art-\(cover.mediaVersionId)-\(cover.resourceId)-\(size)"
  }

  func cover(_ cover: Cover, size: Int) -> Data? {
    guard cover.path != nil else { return nil }
    for candidate in [120, 240, 360, 480] where candidate >= size {
      if let data = read(key(cover, candidate), maximum: 2 * 1024 * 1024, seconds: 7 * 86_400) { return data }
    }
    return nil
  }

  func store(_ data: Data, for cover: Cover, size: Int) {
    guard cover.path != nil, (1...2 * 1024 * 1024).contains(data.count) else { return }
    save(data, key: key(cover, size))
  }

  private func albumKey(_ id: ReaderID) -> String { "detail-" + Wire.digest(Data(id.description.utf8)) }

  /// Give the latest open a unique ticket. Clearing or revoking a book
  /// invalidates even a successful response that has not yet reached disk.
  func startAlbum(_ id: ReaderID) -> ReaderID? {
    guard !stopped, !id.isEmpty, !Task.isCancelled else { return nil }
    let ticket = ReaderID()
    albumReads[id] = ticket
    return ticket
  }

  func cancelAlbum(_ id: ReaderID, ticket: ReaderID) {
    if albumReads[id] == ticket { albumReads[id] = nil }
  }

  func discardAlbum(_ id: ReaderID) {
    guard !stopped else { return }
    albumReads[id] = nil
    populate()
    remove(albumKey(id))
  }

  private func remember(_ snapshot: AlbumSnapshot, key: String) {
    cards[key] = CachedAlbum(preview: AlbumPreview(snapshot.book), savedAt: snapshot.savedAt)
    recent.removeAll { $0 == key }
    memory[key] = nil
    guard snapshot.rowCount <= Self.rowLimit else { return }
    recent.append(key)
    memory[key] = snapshot
    while recent.count > 4 || memory.values.reduce(0, { $0 + $1.rowCount }) > Self.rowLimit {
      memory[recent.removeFirst()] = nil
    }
  }

  private nonisolated func encodedAlbum(_ saved: AlbumSnapshot) async -> Data? {
    // Skip obviously oversized metadata before allocating a JSON buffer.
    guard saved.rowCount <= Self.albumLimit / 64,
      (saved.book.description?.utf8.count ?? 0) < Self.albumLimit,
      !Task.isCancelled, let data = try? Wire.encode(saved), data.count <= Self.albumLimit
    else { return nil }
    return data
  }

  func storeAlbum(_ book: BookDetail, ticket: ReaderID, now: Date = .now) async {
    guard !stopped, albumReads[book.id] == ticket else { return }
    guard let saved = AlbumSnapshot(book, now: now), saved.valid(at: .now) else {
      discardAlbum(book.id)
      return
    }
    let data = await encodedAlbum(saved)
    guard !stopped, albumReads[book.id] == ticket else { return }
    albumReads[book.id] = nil
    guard !Task.isCancelled else { return }
    let key = albumKey(book.id)
    guard let data, save(data, key: key) else { remove(key); return }
    remember(saved, key: key)
  }

  func album(_ id: ReaderID, matching preview: AlbumPreview? = nil, now: Date = .now) -> AlbumSnapshot? {
    guard !stopped, !Task.isCancelled else { return nil }
    let key = albumKey(id)
    guard let saved = readAlbum(key: key, now: now), saved.book.id == id,
      preview?.matches(saved.book) != false
    else { return nil }
    remember(saved, key: key)
    return saved
  }

  private func readAlbum(key: String, now: Date) -> AlbumSnapshot? {
    let saved: AlbumSnapshot
    if let hit = memory[key] {
      saved = hit
    } else {
      guard let data = read(key, maximum: Self.albumLimit, seconds: AlbumSnapshot.lifetime),
        let decoded = try? Wire.decode(AlbumSnapshot.self, from: data),
        let clean = AlbumSnapshot(decoded.book, now: decoded.savedAt)
      else { remove(key); return nil }
      saved = clean
    }
    guard albumKey(saved.book.id) == key, saved.valid(at: now) else { remove(key); return nil }
    return saved
  }

  private func card(_ key: String, now: Date) -> CachedAlbum? {
    if cards[key] == nil, let data = read(key, maximum: Self.albumLimit, seconds: AlbumSnapshot.lifetime) {
      cards[key] = try? CachedAlbum.read(data)
    }
    guard let card = cards[key], card.valid(at: now), albumKey(card.id) == key else {
      remove(key)
      return nil
    }
    return card
  }

  /// At most 24 entries, newest first. Let individual cover reads and
  /// revocations run between files. Never retain whole timelines for a list.
  func albums(now: Date = .now) async -> [CachedAlbum] {
    guard !stopped, !Task.isCancelled else { return [] }
    populate()
    let ordered = records.filter { $0.key.hasPrefix("detail-") }.sorted { $0.value.date > $1.value.date }
    var pending: [(String, Date, CachedAlbum)] = []
    for (key, record) in ordered {
      guard !stopped, !Task.isCancelled else { return [] }
      if records[key]?.date == record.date, let card = card(key, now: now) {
        pending.append((key, record.date, card))
      }
      await Task.yield()
    }
    return pending.compactMap { key, date, album in records[key]?.date == date ? album : nil }
  }

  func releaseMemory() {
    cards.removeAll()
    memory.removeAll()
    recent.removeAll()
  }

  func clear(closing: Bool = false) {
    guard !stopped else { return }
    if closing { stopped = true }
    albumReads.removeAll()
    releaseMemory()
    records = [:]
    try? manager.removeItem(at: folder)
  }
}
