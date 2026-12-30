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
    if let record = records.removeValue(forKey: key) { try? manager.removeItem(at: record.url) }
  }

  private func trim() {
    var space = 48 * 1024 * 1024
    var homes = 6
    var covers = 240
    for (key, record) in records.sorted(by: { $0.value.date > $1.value.date }) {
      let home = key.hasPrefix("home-")
      let age = Date().timeIntervalSince(record.date)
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

  private func save(_ data: Data, key: String) {
    guard !stopped && !Task.isCancelled else { return }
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
    } catch { /* Browsing does not require a writable cache. */  }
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

  func clear(closing: Bool = false) {
    if closing { stopped = true }
    records = [:]
    try? manager.removeItem(at: folder)
  }
}
