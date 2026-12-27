import Foundation

struct ListeningReport: Decodable, Sendable {
  struct Total: Decodable, Sendable {
    let listenedMs: Int64
    let books: Int
  }
  struct Sample: Decodable, Sendable {
    let label: String
    let listenedMs: Int64
  }
  struct Entry: Decodable, Sendable, Identifiable {
    let itemId: ReaderID
    let title: String
    let listenedMs: Int64
    var id: ReaderID { itemId }
  }
  let days: Int
  let timeZone: String
  let startDate: String?
  let previous: Total
  let totals: Total
  let series: [Sample]
  let top: [Entry]
}

extension ListeningReport {
  /// Series labels are MM/DD and don't include a year. Anchor the first
  /// calendar day on the server's date, including New Year and DST changes.
  func byDate(now: Date = Date()) throws -> [String: Int64] {
    guard days == 7 || days == 30, series.count == days,
      let zone = TimeZone(identifier: timeZone)
    else { throw ReaderError.invalidResponse }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let first: Date
    if let startDate {
      let fields = startDate.split(separator: "-").compactMap { Int($0) }
      guard fields.count == 3, (1...9999).contains(fields[0]), (1...12).contains(fields[1]),
        (1...31).contains(fields[2]),
        let day = calendar.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2], hour: 12))
      else { throw ReaderError.invalidResponse }
      first = day
    } else {
      guard let day = calendar.date(byAdding: .day, value: 1 - days, to: now) else { throw ReaderError.invalidResponse }
      first = day
    }
    var values: [String: Int64] = [:]
    for (i, sample) in series.enumerated() {
      guard let date = calendar.date(byAdding: .day, value: i, to: first), sample.listenedMs >= 0 else {
        throw ReaderError.invalidResponse
      }
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      let key = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
      guard sample.label == key || sample.label == String(key.suffix(5)).replacingOccurrences(of: "-", with: "/") else {
        throw ReaderError.invalidResponse
      }
      values[key] = sample.listenedMs
    }
    return values
  }
}

struct SiteNotice: Decodable, Identifiable, Sendable {
  let notificationId: ReaderID
  let feedbackId: ReaderID?
  let kind: String?
  let title: String?
  let status: String?
  let createdAt: Date
  var readAt: Date?
  var id: ReaderID { notificationId }
  var label: String {
    if let title { return title }
    switch status {
    case "resolved": return "反馈已处理"
    case "working": return "反馈正在处理"
    default: return "反馈有新进展"
    }
  }
}

struct Feedback: Decodable, Identifiable, Sendable {
  let feedbackId: ReaderID
  let itemId: ReaderID?
  let message: String
  let reply: String?
  let updatedAt: Date
  let status: String
  let category: String?
  let revision: Int64?
  var id: ReaderID { feedbackId }
}

struct NoticeContent: Sendable {
  let title: String
  let text: String
  let reply: String?
}

extension ReaderAPI {
  func listening(days: Int) async throws -> ListeningReport {
    let query = ["days": String(days), "time_zone": TimeZone.current.identifier]
    return try await get("me/listening", query: query)
  }

  func unreadCount(messages: Bool) async throws -> Int {
    struct Summary: Decodable { let unread: Int }
    let result: Summary = try await get(
      "me/notifications/summary",
      query: messages ? ["include_messages": "true"] : [:]
    )
    return result.unread
  }

  func notices(messages: Bool, unread: Bool, after: ReaderID?) async throws -> [SiteNotice] {
    var query = ["recent": "true"]
    if messages { query["include_messages"] = "true" }
    if unread { query["unread"] = "true" }
    query["after"] = after?.description
    let rows: [SiteNotice] = try await get("me/notifications", query: query)
    guard
      rows.allSatisfy({ row in
        row.id != after && (row.kind == "message" ? messages && row.feedbackId == nil : row.feedbackId != nil)
      })
    else { throw ReaderError.invalidResponse }
    return rows
  }

  func content(_ notice: SiteNotice) async throws -> NoticeContent {
    struct Message: Decodable {
      let messageId: ReaderID
      let title: String
      let body: String
    }
    if let id = notice.feedbackId {
      let entry: Feedback = try await get("me/feedback/\(id)")
      guard entry.id == id else { throw ReaderError.invalidResponse }
      return NoticeContent(title: notice.label, text: entry.message, reply: entry.reply)
    }
    let entry: Message = try await get("me/messages/\(notice.id)")
    guard entry.messageId == notice.id else { throw ReaderError.invalidResponse }
    return NoticeContent(title: entry.title, text: entry.body, reply: nil)
  }

  func deleteNotice(_ notice: ReaderID) async throws {
    try await perform(Request(.delete, "me/notifications/\(notice)", status: 204))
  }

  func markRead(_ notice: ReaderID) async throws {
    try await perform(Request(.put, "me/notifications/\(notice)/read", status: 204))
  }
}

struct ReaderDevice: Decodable, Identifiable, Sendable {
  let deviceId: ReaderID
  let name: String
  let createdAt: Date
  let revokedAt: Date?
  var id: ReaderID { deviceId }
}

extension ReaderAPI {
  func devices(revoked: Bool, cursor: String? = nil) async throws -> Page<ReaderDevice> {
    try await page("devices", query: ["state": revoked ? "revoked" : "active"], cursor: cursor, limit: 100)
  }

  func revokeOtherDevice(_ device: ReaderDevice) async throws {
    guard device.id != identity.deviceId, device.revokedAt == nil else {
      throw ReaderError.explanation("如需离开当前设备，请使用退出登录。")
    }
    let result: ReaderDevice = try await send(Request(.post, "devices/\(device.id)/revoke"))
    guard result.id == device.id, result.revokedAt != nil else { throw ReaderError.invalidResponse }
  }
}
