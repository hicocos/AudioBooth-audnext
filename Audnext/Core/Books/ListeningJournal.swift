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
  private(set) var days: [String: [DayReading]] = [:]
  private(set) var notes: [ReaderID: [IndexedNote]] = [:]
  private(set) var problem: String?
  private var loaded = false
  private var loadedNotes = false

  init(files: DeviceFiles) { self.files = files }

  nonisolated static func key(_ date: Date) -> String {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  private func entries(_ key: String) -> [DayReading] {
    if let saved = days[key] { return saved }
    return (try? files.load(key + ".journal.json")) ?? []
  }

  func prepare() {
    guard !loaded else { return }
    loaded = true
    do {
      for name in try files.names(ending: ".journal.json") {
        let key = String(name.dropLast(".journal.json".count))
        if days[key] == nil { days[key] = entries(key) }
      }
    } catch { problem = ReaderError.message(error) }
  }

  /// Only finalized listening intervals contribute time. A seek can update
  /// the last location, but never turns skipped audio into listening time.
  func record(_ action: PlaybackAction, book: BookDetail, point: Position, heard: Int64?, now: Date = Date()) {
    guard book.timeline?.contains(point) == true else { return }
    let value = action == .listen ? min(120_000, max(0, heard ?? 0)) : 0
    let key = Self.key(now)
    var rows = entries(key)
    var entry: DayReading
    if let index = rows.firstIndex(where: { $0.id == point.mediaVersionId }) {
      entry = rows.remove(at: index)
    } else {
      guard value > 0 else { return }
      entry = DayReading(item: book.id, title: book.title, cover: book.cover, position: point, heard: 0, date: now)
    }
    entry.heard += value
    entry.position = point
    entry.chapter = book.timeline?.chapter(at: point.bookMs)?.title
    entry.date = now
    rows.insert(entry, at: 0)
    days[key] = rows
    do { try files.save(rows, as: key + ".journal.json") } catch { problem = ReaderError.message(error) }
  }

  func remove(day: String) throws {
    guard days[day] != nil, day.utf8.count == 10, day.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }) else {
      return
    }
    try files.remove(day + ".journal.json")
    days[day] = nil
  }

  func prepareNotes() {
    guard !loadedNotes else { return }
    loadedNotes = true
    do {
      for file in try files.names(ending: ".note-index.json") {
        guard let id = ReaderID(String(file.dropLast(".note-index.json".count))), notes[id] == nil else { continue }
        do {
          let entries: [IndexedNote] = try files.load(file) ?? []
          guard entries.allSatisfy({ $0.mark.itemId == id }) else { throw ReaderError.storage }
          notes[id] = entries
        } catch { problem = ReaderError.message(error) }
      }
    } catch { problem = ReaderError.message(error) }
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
    prepareNotes()
    guard var list = notes[mark.itemId] else { return }
    list.removeAll { $0.id == mark.id }
    notes[mark.itemId] = list
    do { try files.save(list, as: mark.itemId.description + ".note-index.json") } catch {
      problem = ReaderError.message(error)
    }
  }
}
