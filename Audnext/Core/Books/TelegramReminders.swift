import Foundation

/// Older sites only advertise a single reminder. Keep optional settings
/// separate so changing delivery never grants an unrelated permission.
struct TelegramReminders: Decodable, Sendable {
  struct Schedule: Decodable, Sendable {
    let leadDays: Int
    let hour: Int
    let endHour: Int
    let days: [Int]?

    var valid: Bool {
      guard (1...30).contains(leadDays), (0...23).contains(hour), endHour > hour, endHour <= 24 else {
        return false
      }
      guard let days else { return true }
      return days.count <= 6 && days.allSatisfy { (0...30).contains($0) } && Set(days).count == days.count
    }
  }

  let username: String?
  let registeredAt: Date
  let revision: Int64
  let subscribed: Bool
  let schedule: Schedule?
  let series: Bool?
  let announcements: Bool?
  let announcementsAvailable: Bool?

  var supportsSeries: Bool { series != nil && schedule?.days?.isEmpty == false }

  func checked() throws -> Self {
    guard (1...9_007_199_254_740_991).contains(revision), schedule?.valid != false else {
      throw ReaderError.invalidResponse
    }
    if let username {
      guard (1...64).contains(username.utf8.count), username.utf8.allSatisfy({ $0.isTokenByte && $0 != 45 }) else {
        throw ReaderError.invalidResponse
      }
    }
    return self
  }

  enum Change: Sendable {
    case expiry(Bool)
    case repeatReminder(Bool)
    case announcement(Bool)

    func matches(_ actual: TelegramReminders) -> Bool {
      switch self {
      case .expiry(let enabled): actual.subscribed == enabled
      case .repeatReminder(let enabled): actual.subscribed && actual.series == enabled
      case .announcement(let enabled): actual.announcements == enabled
      }
    }
  }

  func payload(for choice: Change) throws -> Data {
    struct RequestBody: Encodable {
      let revision: Int64
      var subscribed: Bool?
      var series: Bool?
      var announcements: Bool?
    }
    _ = try checked()
    var body = RequestBody(revision: revision)
    let unavailable = ReaderError.explanation("站点暂未开放此项提醒，请刷新后再试。")
    switch choice {
    case .expiry(let enabled):
      guard !enabled || schedule != nil else { throw unavailable }
      body.subscribed = enabled
    case .repeatReminder(let enabled):
      guard subscribed, supportsSeries else { throw unavailable }
      body.subscribed = true
      body.series = enabled
    case .announcement(let enabled):
      guard announcements != nil, !enabled || announcementsAvailable == true else { throw unavailable }
      body.announcements = enabled
    }
    return try Wire.encode(body)
  }
}

extension ReaderAPI {
  func telegramReminders() async throws -> TelegramReminders {
    let value: TelegramReminders = try await get("me/telegram")
    return try value.checked()
  }

  func updateTelegram(_ original: TelegramReminders, change: TelegramReminders.Change) async throws -> TelegramReminders
  {
    let body = try original.payload(for: change)
    let result: TelegramReminders = try await send(Request(.put, "me/telegram", body: body))
    guard result.revision >= original.revision, change.matches(result) else { throw ReaderError.invalidResponse }
    return try result.checked()
  }
}
