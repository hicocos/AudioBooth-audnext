import Foundation

struct MembershipWallet: Decodable, Sendable {
  struct Rules: Decodable, Sendable {
    let checkinPoints: Int
    let streakBonus: Int
    let listenMinutes: Int
    let listenPoints: Int
    let weeklyBonus: Int
    let weekDiscount: Int
    let monthDiscount: Int
    let yearDiscount: Int
    var valid: Bool {
      (1...1440).contains(listenMinutes)
        && [checkinPoints, streakBonus, listenPoints, weeklyBonus].allSatisfy { (0...1_000_000).contains($0) }
        && [weekDiscount, monthDiscount, yearDiscount].allSatisfy { (0...90).contains($0) }
    }
  }

  struct Progress: Decodable, Sendable {
    let day: String
    let checkedIn: Bool
    let streak: Int
    let listenedMs: Int64
    let week: [Int]
    let listeningClaimed: Bool

    var valid: Bool {
      guard day.utf8.count == 10, day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
        streak >= 0, listenedMs >= 0, week.count <= 7, Set(week).count == week.count
      else { return false }
      return week.allSatisfy { (1...7).contains($0) }
    }
  }

  struct Receipt: Decodable, Identifiable, Sendable {
    let idempotencyKey: ReaderID
    let kind: String
    let delta: Int64
    let balanceAfter: Int64
    let membershipExpiresAt: Date?
    let days: Int?
    let createdAt: Date
    let reason: String?
    var id: ReaderID { idempotencyKey }
    var label: String {
      switch kind {
      case "checkin": "每日签到"
      case "listening": "收听奖励"
      case "renew": "积分续期 \(days ?? 0) 天"
      case "extend": "会员延期 \(days ?? 0) 天"
      case "adjust": "积分调整"
      default: "积分变动"
      }
    }

    func matches(_ order: MembershipOrder) -> Bool {
      kind == "renew" && id == order.id && days == order.days
        && delta < 0 && delta >= -order.maxPoints && balanceAfter >= 0
    }
  }

  enum Term: String, Decodable, Sendable {
    case permanent, active, grace, expired
    var label: String {
      switch self {
      case .permanent: "长期有效"
      case .active: "有效期内"
      case .grace: "宽限期内"
      case .expired: "已到期"
      }
    }
  }
  enum Reward: String, Encodable, Sendable { case checkin, listening }

  let enabled: Bool
  let pointsPerDay: Int64
  let balance: Int64
  let membershipStatus: Term
  let membershipExpiresAt: Date?
  let graceEndsAt: Date?
  let items: [Receipt]
  let rewards: Rules
  let progress: Progress?

  var valid: Bool {
    (1...2_147_483_647).contains(pointsPerDay) && (0...9_007_199_254_740_991).contains(balance)
      && rewards.valid && progress?.valid != false && items.count <= 50
      && Set(items.map(\.id)).count == items.count
  }

  func eligible(_ task: Reward) -> Bool {
    guard valid, enabled, let progress else { return false }
    switch task {
    case .checkin: return rewards.checkinPoints > 0 && !progress.checkedIn
    case .listening:
      return rewards.listenPoints > 0 && !progress.listeningClaimed
        && progress.listenedMs >= Int64(rewards.listenMinutes) * 60_000
    }
  }

  func price(days: Int) -> Int64? {
    guard valid, enabled, membershipStatus == .active || membershipStatus == .grace,
      (1...3650).contains(days)
    else { return nil }
    let discount: Int
    switch days {
    case 7: discount = rewards.weekDiscount
    case 30: discount = rewards.monthDiscount
    case 365: discount = rewards.yearDiscount
    default: discount = 0
    }
    return (pointsPerDay * Int64(days) * Int64(100 - discount) + 99) / 100
  }
}

struct MembershipOrder: Codable, Sendable, Identifiable, Equatable {
  let id: ReaderID
  let days: Int
  let maxPoints: Int64

  static func parseDays(_ text: String) -> Int? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, value.utf8.count <= 24 else { return nil }
    var number = 0
    for character in value {
      guard character.isNumber, let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
      number = number * 10 + digit
      guard number <= 3650 else { return nil }
    }
    return number > 0 ? number : nil
  }

  init?(_ days: Int, wallet: MembershipWallet) {
    guard let cost = wallet.price(days: days), wallet.balance >= cost else { return nil }
    id = ReaderID()
    self.days = days
    maxPoints = cost
  }

  var valid: Bool {
    !id.isEmpty && (1...3650).contains(days) && (1...Int64(days) * 2_147_483_647).contains(maxPoints)
  }
}

extension ReaderAPI {
  func wallet() async throws -> MembershipWallet {
    let value: MembershipWallet = try await get("me/membership-points")
    guard value.valid else { throw ReaderError.invalidResponse }
    return value
  }

  func claim(
    _ reward: MembershipWallet.Reward,
    using wallet: MembershipWallet,
    proof: VerificationProof? = nil
  ) async throws -> MembershipWallet {
    struct Claim: Encodable {
      let task: MembershipWallet.Reward
      let day: String
      let geetest: VerificationProof?
    }
    guard wallet.eligible(reward), let today = wallet.progress?.day, proof == nil || reward == .checkin else {
      throw ReaderError.explanation("当前任务暂不可领取，请刷新后查看。")
    }
    try proof?.validate()
    let body = try Wire.encode(Claim(task: reward, day: today, geetest: proof))
    let current: MembershipWallet = try await send(Request(.post, "me/membership-points/claim", body: body))
    guard current.valid, current.progress?.day == today,
      (reward == .checkin ? current.progress?.checkedIn : current.progress?.listeningClaimed) == true
    else { throw ReaderError.invalidResponse }
    return current
  }

  func renewMembership(_ order: MembershipOrder) async throws -> MembershipWallet.Receipt {
    struct Quote: Encodable { let days: Int; let maxPoints: Int64 }
    guard order.valid else { throw ReaderError.invalidResponse }
    let body = try Wire.encode(Quote(days: order.days, maxPoints: order.maxPoints))
    let receipt: MembershipWallet.Receipt = try await idempotent(
      Request(.post, "me/renew-membership", body: body, key: order.id)
    )
    guard receipt.matches(order) else { throw ReaderError.invalidResponse }
    return receipt
  }
}

/// Persist one confirmed quote per signed-in device before the POST. If its
/// response is lost, inspect the wallet or resubmit the identical order.
/// Looking at the wallet never initiates a renewal.
@MainActor struct MembershipOrders {
  let files: DeviceFiles
  private let filename = "membership-order.json"

  func pending() throws -> MembershipOrder? {
    let order: MembershipOrder? = try files.load(filename)
    guard order?.valid != false else { throw ReaderError.storage }
    return order
  }

  func reconcile(with value: MembershipWallet) throws -> MembershipOrder? {
    guard let order = try pending() else { return nil }
    guard value.valid, value.items.contains(where: { $0.matches(order) }) else { return order }
    try files.remove(filename)
    return nil
  }

  func submit(_ order: MembershipOrder, api: ReaderAPI) async throws -> MembershipWallet.Receipt {
    guard order.valid, files.folder.lastPathComponent == api.identity.deviceKey else {
      throw ReaderError.invalidSession
    }
    if let saved = try pending(), saved != order {
      throw ReaderError.explanation("上次续期结果尚未确认，请先核对积分记录。")
    }
    try files.save(order, as: filename)
    do {
      let receipt = try await api.renewMembership(order)
      if try pending() == order { try files.remove(filename) }
      return receipt
    } catch let failure as ReaderError {
      if ["POINTS_PRICE_CHANGED", "POINTS_DISABLED", "MEMBERSHIP_PERMANENT", "INSUFFICIENT_POINTS"].contains(
        failure.code ?? ""
      ),
        try pending() == order
      {
        try files.remove(filename)
      }
      throw failure
    }
  }
}
