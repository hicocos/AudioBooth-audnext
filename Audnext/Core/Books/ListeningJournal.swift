import Foundation
import Observation

struct DayReading: Codable, Identifiable, Sendable {
  let item: ReaderID
  let title: String
  let cover: Cover?
  var position: Position
  var chapter: String?
  var heard: Int64
  var date: Date
  var id: ReaderID { position.mediaVersionId }

  fileprivate func matches(_ text: String) -> Bool {
    text.isEmpty || title.localizedStandardContains(text) || chapter?.localizedStandardContains(text) == true
  }
}

/// The list is filtered, but the calendar always describes all listening.
/// Keep a snapshot so selecting a day or changing the goal never rescans it.
struct JournalSearch: Equatable, Sendable {
  let text: String
  let revision: Int

  struct Result: Sendable {
    let input: JournalSearch
    let amounts: [String: Int64]
    let groups: [String: [DayReading]]
    let dates: [String]

    func dates(for selected: String?) -> [String] {
      guard let selected else { return dates }
      return groups[selected] == nil ? [] : [selected]
    }
  }

  func results(_ days: [String: [DayReading]]) async throws -> Result {
    let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var groups: [String: [DayReading]] = [:]
    var amounts: [String: Int64] = [:]
    for (day, rows) in days where !rows.isEmpty {
      try Task.checkCancellation()
      var total: Int64 = 0
      var matching: [DayReading] = []
      for (index, row) in rows.enumerated() {
        if index.isMultiple(of: 64) { try Task.checkCancellation() }
        total = ListeningJournal.sum(total, row.heard)
        if !word.isEmpty && row.matches(word) { matching.append(row) }
      }
      amounts[day] = total
      if word.isEmpty { groups[day] = rows } else if !matching.isEmpty { groups[day] = matching }
    }
    try Task.checkCancellation()
    return Result(input: self, amounts: amounts, groups: groups, dates: groups.keys.sorted(by: >))
  }
}

struct IndexedNote: Codable, Identifiable, Sendable {
  let mark: Bookmark
  let title: String
  let chapter: String?
  var id: ReaderID { mark.id }
}

@MainActor @Observable
final class ListeningJournal {
  private let files: DeviceFiles
  private(set) var historyRevision = 0
  private(set) var days: [String: [DayReading]] = [:] {
    didSet { historyRevision &+= 1 }
  }
  private(set) var notesRevision = 0
  private(set) var notes: [ReaderID: [IndexedNote]] = [:] {
    didSet { notesRevision &+= 1 }
  }
  private(set) var problem: String?
  private var loaded = false
  private var loadedNotes = false
  private var removedDays = Set<String>()
  private var loading: Task<JournalSnapshot, Never>?

  init(files: DeviceFiles) { self.files = files }

  nonisolated static func key(_ date: Date, zone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  private func entries(_ key: String) -> [DayReading] {
    if let saved = days[key] { return saved }
    return (try? files.load(key + ".journal.json")) ?? []
  }

  /// Read and decode historical files away from the audio/UI thread.
  /// Concurrent requests share the snapshot. In-memory writes and deletions
  /// made while it was loading always take precedence over the snapshot.
  func prepare() async {
    guard !loaded else { return }
    let work = loading ?? Task.detached(priority: .utility) { [files] in JournalSnapshot(files: files) }
    loading = work
    let value = await work.value
    guard !loaded else { return }
    loading = nil
    loaded = true
    loadedNotes = true
    days.merge(value.days.filter { !removedDays.contains($0.key) }) { live, _ in live }
    notes.merge(value.notes) { live, _ in live }
    if value.damaged { problem = "部分本机记录无法读取，其他记录仍可查看。" }
  }

  func loadToday(_ date: Date = Date()) {
    let key = Self.key(date)
    if days[key] == nil && !removedDays.contains(key) { days[key] = entries(key) }
  }

  /// The local history tab shows the most recent position per edition.
  /// Daily listening totals stay in the calendar and are not rewritten.
  nonisolated static func latest(_ days: [String: [DayReading]], query: String) async throws -> [DayReading] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var entries: [ReaderID: DayReading] = [:]
    for rows in days.values {
      try Task.checkCancellation()
      for row in rows where row.heard > 0 {
        if let prior = entries[row.id], prior.date >= row.date { continue }
        entries[row.id] = row
      }
    }
    var matching: [DayReading] = []
    for (index, row) in entries.values.enumerated() {
      if index.isMultiple(of: 64) { try Task.checkCancellation() }
      if row.matches(text) { matching.append(row) }
    }
    try Task.checkCancellation()
    return matching.sorted { $0.date > $1.date }
  }

  /// Only finalized listening intervals contribute time. A seek can update
  /// the last location, but never turns skipped audio into listening time.
  func record(
    _ action: PlaybackAction,
    book: BookDetail,
    point: Position,
    heard: Int64?,
    heardRange: Range<Int64>? = nil,
    now: Date = Date()
  ) {
    guard let timeline = book.timeline, timeline.contains(point) else { return }
    let value = action == .listen ? min(120_000, max(0, heard ?? 0)) : 0
    if value > 0 {
      let midnight = Calendar(identifier: .gregorian).startOfDay(for: now)
      let since = max(0, Int64((now.timeIntervalSince(midnight) * 1000).rounded()))
      if since < value {
        // Meter intervals are at most two minutes. Split the wall time
        // once, interpolating the original book clock even at high speed.
        let portion = value - since
        let start = min(point.bookMs, max(0, heardRange?.lowerBound ?? (point.bookMs - value)))
        let fraction = Double(portion) / Double(value)
        let split = start + Int64((Double(point.bookMs - start) * fraction).rounded(.down))
        append(
          book: book,
          point: timeline.position(at: split),
          value: portion,
          now: midnight.addingTimeInterval(-0.001)
        )
        if since > 0 { append(book: book, point: point, value: since, now: now) }
        return
      }
    }
    append(book: book, point: point, value: value, now: now)
  }

  private func append(book: BookDetail, point: Position, value: Int64, now: Date) {
    let key = Self.key(now)
    var rows = entries(key)
    var entry: DayReading
    if let index = rows.firstIndex(where: { $0.id == point.mediaVersionId }) {
      entry = rows.remove(at: index)
    } else {
      guard value > 0 else { return }
      entry = DayReading(item: book.id, title: book.title, cover: book.cover, position: point, heard: 0, date: now)
    }
    entry.heard = Self.sum(entry.heard, value)
    entry.position = point
    entry.chapter = book.timeline?.chapter(at: point.bookMs)?.title
    entry.date = now
    rows.insert(entry, at: 0)
    removedDays.remove(key)
    days[key] = rows
    do { try files.save(rows, as: key + ".journal.json") } catch { problem = ReaderError.message(error) }
  }

  func remove(day: String) throws {
    guard days[day] != nil, day.utf8.count == 10, day.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }) else {
      return
    }
    try files.remove(day + ".journal.json")
    days[day] = nil
    removedDays.insert(day)
  }

  nonisolated static func sum(_ original: Int64, _ added: Int64) -> Int64 {
    let current = max(0, original)
    return current + min(max(0, added), Int64.max - current)
  }

  func loadNotes(for item: ReaderID) {
    guard notes[item] == nil, !loadedNotes else { return }
    let filename = item.description + ".note-index.json"
    if let entries: [IndexedNote] = try? files.load(filename),
      entries.allSatisfy({ $0.mark.itemId == item })
    {
      notes[item] = entries
    }
  }

  func index(
    _ marks: [Bookmark],
    item: ReaderID,
    title: String,
    timeline: Timeline?,
    complete: Bool,
    fallbackChapter: String? = nil
  ) {
    let name = item.description + ".note-index.json"
    var list: [IndexedNote] = notes[item] ?? (try? files.load(name)) ?? []
    if complete {
      let ids = Set(marks.filter { $0.itemId == item }.map(\.id))
      list.removeAll { !ids.contains($0.id) }
    }
    var byId: [ReaderID: IndexedNote] = [:]
    for entry in list { byId[entry.id] = entry }
    for mark in marks where mark.itemId == item {
      if let saved = byId[mark.id], saved.mark.revision > mark.revision { continue }
      let known = byId[mark.id]
      let samePoint = known?.mark.position == mark.position
      let chapter =
        timeline?.contains(mark.position) == true
        ? timeline?.chapter(at: mark.position.bookMs)?.title
        : fallbackChapter ?? (samePoint ? known?.chapter : nil)
      byId[mark.id] = IndexedNote(mark: mark, title: title, chapter: chapter)
    }
    list = byId.values.sorted { $0.mark.updatedAt > $1.mark.updatedAt }
    notes[item] = list
    do {
      if list.isEmpty { try files.remove(name) } else { try files.save(list, as: name) }
    } catch { problem = ReaderError.message(error) }
  }

  func removeMark(_ mark: Bookmark) {
    loadNotes(for: mark.itemId)
    guard var list = notes[mark.itemId] else { return }
    list.removeAll { $0.id == mark.id }
    notes[mark.itemId] = list
    do { try files.save(list, as: mark.itemId.description + ".note-index.json") } catch {
      problem = ReaderError.message(error)
    }
  }
}

private struct JournalSnapshot: Sendable {
  var days: [String: [DayReading]] = [:]
  var notes: [ReaderID: [IndexedNote]] = [:]
  var damaged = false

  init(files: DeviceFiles) {
    do {
      for file in try files.names(ending: ".journal.json") {
        let key = String(file.dropLast(".journal.json".count))
        guard key.count == 10, let rows: [DayReading] = try? files.load(file),
          Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ $0.heard >= 0 })
        else {
          damaged = true
          continue
        }
        days[key] = rows
      }
      for file in try files.names(ending: ".note-index.json") {
        guard let id = ReaderID(String(file.dropLast(".note-index.json".count))),
          let rows: [IndexedNote] = try? files.load(file),
          Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ $0.mark.itemId == id })
        else {
          damaged = true
          continue
        }
        notes[id] = rows
      }
    } catch { damaged = true }
  }
}

/// Keep summaries and calendar intensity on the same 30 calendar days.
/// Audio position and wall time spent listening are deliberately separate.
struct ListeningPeriod: Sendable {
  let dates: [Date]
  let keys: [String]
  let values: [Int64]
  let goal: Int64
  var today: Int64 { values.last ?? 0 }
  var total: Int64 { values.reduce(0, ListeningJournal.sum) }
  var maximum: Int64 { max(1, values.max() ?? 0) }
  var activeDays: Int { values.filter { $0 > 0 }.count }
  var targetDays: Int { goal > 0 ? values.filter { $0 >= goal }.count : 0 }

  var latestWeek: Int64 { values.suffix(7).reduce(0, ListeningJournal.sum) }
  var priorWeek: Int64 { values.dropLast(7).suffix(7).reduce(0, ListeningJournal.sum) }
  var longestStreak: Int {
    var best = 0
    var days = 0
    for value in values {
      days = value > 0 ? days + 1 : 0
      best = max(best, days)
    }
    return best
  }
  var mostListenedDay: String? {
    guard let peak = values.max(), peak > 0, let index = values.lastIndex(of: peak) else { return nil }
    return keys[index]
  }

  init(amounts: [String: Int64], minutes: Int, ending date: Date = Date(), zone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let end = calendar.startOfDay(for: date)
    dates = (-29...0).compactMap { calendar.date(byAdding: .day, value: $0, to: end) }
    keys = dates.map { ListeningJournal.key($0, zone: zone) }
    values = keys.map { max(0, amounts[$0, default: 0]) }
    goal = Int64(max(0, min(minutes, 1_440))) * 60_000
  }
}

extension Array where Element == DayReading {
  var listenedMs: Int64 { reduce(0) { ListeningJournal.sum($0, $1.heard) } }
}
