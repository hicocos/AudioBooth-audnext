import Foundation

/// The server uses R- plus twelve base-32 characters. Normalize grouping
/// only. Never put the supplied code in a saved order or confirmation.
struct RenewalCode: Sendable {
  fileprivate let value: String
  var ending: String { String(value.suffix(4)) }

  init(_ input: String) throws {
    let invalid = ReaderError.server(422, "RENEWAL_CODE_FORMAT")
    guard input.utf8.count <= 128 else { throw invalid }
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix("R-") || text.hasPrefix("r-") else { throw invalid }
    let body = text.dropFirst(2).filter { !$0.isWhitespace && $0 != "-" }
    let alphabet = "23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjklmnpqrstuvwxyz"
    guard body.utf8.count == 12, body.allSatisfy({ $0.isASCII && alphabet.contains($0) }) else { throw invalid }
    value = "R-" + body.uppercased()
  }
}

struct RenewalOffer: Codable, Sendable, Equatable {
  let previewId: ReaderID
  let validUntil: Date
  let days: Int?
  let previousExpiry: Date
  let membershipExpiresAt: Date?

  var valid: Bool {
    guard !previewId.isEmpty else { return false }
    if let days, let expiry = membershipExpiresAt {
      return (1...3650).contains(days) && expiry > previousExpiry
        && expiry.timeIntervalSince(previousExpiry) >= Double(days) * 86400 - 1
    }
    return days == nil && membershipExpiresAt == nil
  }

  static func read(_ data: Data) throws -> Self {
    // Missing fields must not be interpreted as a permanent membership.
    try requireTermFields(data)
    let offer: Self = try Wire.decode(from: data)
    guard offer.valid else { throw ReaderError.invalidResponse }
    return offer
  }

  private static func requireTermFields(_ data: Data) throws {
    struct Term: Decodable {
      enum Key: String, CodingKey { case days, membershipExpiresAt }
      init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        guard values.contains(.days), values.contains(.membershipExpiresAt) else { throw ReaderError.invalidResponse }
      }
    }
    _ = try Wire.decode(Term.self, from: data)
  }

  func validateReceipt(_ data: Data) throws -> Date? {
    struct Receipt: Decodable {
      let redeemedAt: Date
      let days: Int?
      let previousExpiry: Date
      let membershipExpiresAt: Date?
    }
    try Self.requireTermFields(data)
    let receipt: Receipt = try Wire.decode(from: data)
    guard valid, receipt.days == days, receipt.previousExpiry == previousExpiry else {
      throw ReaderError.invalidResponse
    }
    // A reader in the grace period receives the days from the time of
    // confirmation, so the receipt can be later than the original preview.
    if let days, let estimate = membershipExpiresAt {
      let expected = max(previousExpiry, receipt.redeemedAt).addingTimeInterval(Double(days) * 86400)
      guard let end = receipt.membershipExpiresAt, end >= estimate.addingTimeInterval(-1),
        abs(end.timeIntervalSince(expected)) < 60
      else { throw ReaderError.invalidResponse }
      return end
    }
    guard receipt.membershipExpiresAt == nil else { throw ReaderError.invalidResponse }
    return nil
  }
}

/// A confirmed operation can be retried from the same site and account.
/// Neither the password nor the code, proof or session is serializable here.
struct RenewalSubmission: Codable, Sendable, Equatable {
  enum Kind: Codable, Sendable, Equatable {
    case voucher(RenewalOffer)
    case points(MembershipOrder)
  }
  fileprivate let scope: String
  let kind: Kind

  var valid: Bool {
    switch kind {
    case .voucher(let offer): offer.valid
    case .points(let order): order.valid
    }
  }
}

struct RenewalResult: Sendable {
  let expires: Date?
  let spent: Int64?
  let balance: Int64?
}

/// Signed-in actions always use /me and the current cookie. A reader in the
/// grace period can instead prove their password for each /auth request.
/// Querying a balance or previewing a code can never submit a purchase.
@MainActor
struct MembershipAccess {
  private let site: Site
  private let api: ReaderAPI?
  private let username: String?
  private let scope: String
  private var key: String { "pending.renewal." + scope }
  private var prefix: String { api == nil ? "auth/" : "me/" }

  init(site: Site, username name: String, api: ReaderAPI? = nil) throws {
    self.site = site
    self.api = api
    if let api {
      guard api.identity.origin == site.origin else { throw ReaderError.invalidSession }
      username = nil
      scope = "reader." + api.identity.accountKey
    } else {
      let account = name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard (1...128).contains(account.unicodeScalars.count), !account.contains("\0"),
        account.rangeOfCharacter(from: .newlines) == nil
      else { throw ReaderError.explanation("请先填写用户名。") }
      username = account
      scope = "public." + Wire.digest(Data("\(site.origin.value)\n\(account.lowercased())".utf8))
    }
  }

  private struct Form: Encodable {
    let username: String?
    let password: String?
    let geetest: VerificationProof?
    var code: String?
    var previewId: ReaderID?
    var days: Int?
    var maxPoints: Int64?
  }

  private func form(_ password: String, _ proof: VerificationProof?) throws -> Form {
    if let username {
      guard (1...1024).contains(password.unicodeScalars.count), !password.contains("\0") else {
        throw ReaderError.explanation("请输入当前站点的密码。")
      }
      try proof?.validate()
      return Form(username: username, password: password, geetest: proof)
    }
    return Form(username: nil, password: nil, geetest: nil)
  }

  private func send(_ request: Request) async throws -> Data {
    if let api { return try await api.data(request) }
    return try await site.send(request, cookie: nil).check(request.status)
  }

  func pending() throws -> RenewalSubmission? {
    guard let data = try site.store.read(key) else { return nil }
    guard let stored = try? JSONDecoder().decode(RenewalSubmission.self, from: data),
      stored.scope == scope, stored.valid
    else { throw ReaderError.storage }
    return stored
  }

  func clear(_ submitted: RenewalSubmission) throws {
    if try pending() == submitted { try site.store.write(nil, for: key) }
  }

  func preview(
    _ code: RenewalCode,
    password: String = "",
    proof: VerificationProof? = nil
  ) async throws -> RenewalSubmission {
    guard try pending() == nil else { throw ReaderError.explanation("上次续期结果尚未确认，请先核对原申请。") }
    var body = try form(password, proof)
    body.code = code.value
    let request = Request(.post, prefix + "renewal-code/preview", body: try Wire.encode(body))
    let offer = try RenewalOffer.read(await send(request))
    guard offer.validUntil > Date() else { throw ReaderError.server(409, "RENEWAL_PREVIEW_CHANGED") }
    return RenewalSubmission(scope: scope, kind: .voucher(offer))
  }

  func wallet(password: String, proof: VerificationProof? = nil) async throws -> MembershipWallet {
    guard api == nil else { throw ReaderError.invalidSession }
    let body = try Wire.encode(form(password, proof))
    let data = try await send(Request(.post, "auth/membership-points", body: body))
    let wallet: MembershipWallet = try Wire.decode(from: data)
    guard wallet.valid else { throw ReaderError.invalidResponse }
    if let saved = try pending(), case .points(let order) = saved.kind,
      wallet.items.contains(where: { $0.matches(order) })
    {
      try clear(saved)
    }
    return wallet
  }

  func points(_ order: MembershipOrder) throws -> RenewalSubmission {
    guard api == nil, order.valid else { throw ReaderError.invalidSession }
    return RenewalSubmission(scope: scope, kind: .points(order))
  }

  func confirm(
    _ submitted: RenewalSubmission,
    password: String = "",
    proof: VerificationProof? = nil
  ) async throws -> RenewalResult {
    guard submitted.scope == scope, submitted.valid else { throw ReaderError.invalidSession }
    let previous = try pending()
    guard previous == nil || previous == submitted else {
      throw ReaderError.explanation("上次续期结果尚未确认，请先核对原申请。")
    }
    var body = try form(password, proof)
    let request: Request
    switch submitted.kind {
    case .voucher(let offer):
      // Only replay a previously approved operation after preview expiry.
      // The server can still return the original receipt for that ID.
      guard previous != nil || offer.validUntil > Date() else {
        throw ReaderError.server(409, "RENEWAL_PREVIEW_CHANGED")
      }
      body.previewId = offer.previewId
      request = Request(.post, prefix + "renewal-code/confirm", body: try Wire.encode(body))
    case .points(let order):
      guard api == nil else { throw ReaderError.invalidSession }
      body.days = order.days
      body.maxPoints = order.maxPoints
      request = Request(.post, "auth/renew-membership", body: try Wire.encode(body), key: order.id)
    }
    try Task.checkCancellation()
    try site.store.write(JSONEncoder().encode(submitted), for: key)
    do {
      let data = try await send(request)
      let result: RenewalResult
      switch submitted.kind {
      case .voucher(let offer):
        result = RenewalResult(expires: try offer.validateReceipt(data), spent: nil, balance: nil)
      case .points(let order):
        let receipt: MembershipWallet.Receipt = try Wire.decode(from: data)
        guard receipt.matches(order), let expiry = receipt.membershipExpiresAt, expiry > receipt.createdAt else {
          throw ReaderError.invalidResponse
        }
        result = RenewalResult(expires: expiry, spent: -receipt.delta, balance: receipt.balanceAfter)
      }
      try clear(submitted)
      return result
    } catch let failure as ReaderError {
      // Keep uncertain outcomes. A new request ID could spend a second use.
      let code = failure.code ?? ""
      let refused =
        code.hasPrefix("RENEWAL_")
        || [
          "POINTS_PRICE_CHANGED", "POINTS_DISABLED", "INSUFFICIENT_POINTS", "MEMBERSHIP_PERMANENT",
        ].contains(code)
      if refused
        || (previous == nil
          && (failure.isUnauthorized || failure.isForbidden
            || code.hasPrefix("GEETEST_") || failure == .localPaused))
      {
        try clear(submitted)
      } else if previous == nil, case .server(404, _, _) = failure {
        try clear(submitted)
      }
      throw failure
    }
  }
}
