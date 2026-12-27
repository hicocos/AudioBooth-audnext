import Foundation

struct ListeningEntry: Decodable, Identifiable, Sendable {
  let eventId: ReaderID
  let sessionId: ReaderID
  let deviceId: ReaderID
  let intervalStart: Position
  let position: Position
  let listenedMs: Int64
  let clientAt: Date?
  let committedAt: Date
  var id: ReaderID { eventId }
  var time: Date { clientAt ?? committedAt }
}

/// Receipt order can differ from listening order after an offline upload.
/// Join only adjacent intervals from one branch; a jump starts a new row.
struct ListeningSpan: Identifiable, Sendable {
  var id: ReaderID
  let session: ReaderID
  let device: ReaderID
  let start: Position
  var end: Position
  var heard: Int64
  var time: Date

  static func grouped(_ items: [ListeningEntry]) -> [Self] {
    let entries = items.sorted {
      if $0.time == $1.time { return $0.intervalStart.bookMs < $1.intervalStart.bookMs }
      return $0.time < $1.time
    }
    var spans: [Self] = []
    for entry in entries {
      guard entry.intervalStart.mediaVersionId == entry.position.mediaVersionId,
        entry.position.bookMs > entry.intervalStart.bookMs, (1...120_000).contains(entry.listenedMs)
      else { continue }
      if var last = spans.last, last.session == entry.sessionId, last.device == entry.deviceId,
        last.end == entry.intervalStart, entry.time.timeIntervalSince(last.time) <= Double(entry.listenedMs) / 1000 + 20
      {
        last.id = entry.id
        last.end = entry.position
        last.time = entry.time
        last.heard += entry.listenedMs
        spans[spans.count - 1] = last
      } else {
        spans.append(
          Self(
            id: entry.id,
            session: entry.sessionId,
            device: entry.deviceId,
            start: entry.intervalStart,
            end: entry.position,
            heard: entry.listenedMs,
            time: entry.time
          )
        )
      }
    }
    return spans.reversed()
  }
}

extension ReaderAPI {
  func listeningHistory(item: ReaderID, cursor: String? = nil) async throws -> Page<ListeningEntry> {
    try await page("items/\(item)/history", cursor: cursor, limit: 100)
  }
}
