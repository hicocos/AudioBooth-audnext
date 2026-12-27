import Foundation
import Testing

@testable import AudnextCore

func sampleWallet(
  hearing: Int64 = 300_000,
  points: Int64 = 500,
  sale: Int = 5,
  status: String = "active",
  claimed: Bool = false,
  receipts: String = ""
) -> Data {
  Data(
    """
    {"enabled":true,"points_per_day":3,"balance":\(points),"membership_status":"\(status)",
    "items":[\(receipts)],"rewards":{"checkin_points":3,"streak_bonus":1,"listen_minutes":5,"listen_points":2,
    "weekly_bonus":5,"week_discount":\(sale),"month_discount":8,"year_discount":10},
    "progress":{"day":"2026-12-28","checked_in":\(claimed),"streak":4,"listened_ms":\(hearing),
    "week":[1,2],"listening_claimed":false,"listening_days":3}}
    """.utf8
  )
}

private func bill(_ order: MembershipOrder, delta: Int64 = -20) -> String {
  """
  {"idempotency_key":"\(order.id)","kind":"renew","days":7,"delta":\(delta),
  "balance_after":480,"created_at":"2026-12-28T01:05:00Z"}
  """
}

@Test func rewardsAndDiscountsUseTheSiteDayAndExactIntegerCeiling() async throws {
  let current: MembershipWallet = try Wire.decode(from: sampleWallet())
  #expect(current.valid && current.eligible(.listening))
  #expect(current.price(days: 7) == 20)
  #expect(current.price(days: 30) == 83)
  #expect(current.price(days: 365) == 986)
  #expect(current.price(days: 366) == 1098)
  #expect(current.price(days: 3650) == 10950)
  #expect(current.price(days: 1) == 3)
  #expect(current.price(days: 3651) == nil && current.price(days: 0) == nil)
  #expect(MembershipOrder.parseDays(" ３６５０ ") == 3650)
  #expect(MembershipOrder.parseDays("3.5") == nil && MembershipOrder.parseDays("-4") == nil)
  #expect(MembershipOrder.parseDays("12天") == nil)
  #expect(MembershipOrder.parseDays("10000000000000000000000") == nil)
  #expect(MembershipOrder(365, wallet: current) == nil)
  let forever: MembershipWallet = try Wire.decode(from: sampleWallet(status: "permanent"))
  #expect(forever.price(days: 7) == nil)
  let unavailable: MembershipWallet = try Wire.decode(from: sampleWallet(hearing: 299_999))
  #expect(!unavailable.eligible(.listening))
  let tooHigh: MembershipWallet = try Wire.decode(from: sampleWallet(sale: 91))
  #expect(!tooHigh.valid && tooHigh.price(days: 7) == nil)
  let stub = Stub { request, _ in
    #expect(request.url?.path == "/api/v1/me/membership-points/claim")
    let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: String]
    #expect(body == ["day": "2026-12-28", "task": "checkin"])
    return Response(200, data: sampleWallet(claimed: true))
  }
  let api = try Fixture.client(stub)
  let result = try await api.claim(.checkin, using: current)
  #expect(!result.eligible(.checkin))
  await #expect(throws: ReaderError.self) { try await api.claim(.checkin, using: result) }
  #expect(await stub.all().count == 1)
}

@Test(arguments: ["retry", "reconcile", "priceChanged", "overcharge"])
@MainActor func lostRenewalResponseUsesTheOriginalQuoteAfterColdStart(scenario: String) async throws {
  let wallet: MembershipWallet = try Wire.decode(from: sampleWallet())
  let order = try #require(MembershipOrder(7, wallet: wallet))
  let other = try #require(MembershipOrder(7, wallet: wallet))
  let stub = Stub { request, count in
    #expect(request.url?.path == "/api/v1/me/renew-membership")
    #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == order.id.description)
    #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
    let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Int]
    #expect(body == ["days": 7, "max_points": 20])
    if scenario == "priceChanged" { return Response(409, data: Data(#"{"code":"POINTS_PRICE_CHANGED"}"#.utf8)) }
    if scenario == "overcharge" { return Response(200, data: Data(bill(order, delta: -21).utf8)) }
    if count <= 2 { throw ReaderError.network }
    return Response(200, data: Data(bill(order).utf8))
  }
  let api = try Fixture.client(stub)
  let files = try deviceFiles(api)
  defer {
    try? FileManager.default.removeItem(at: files.folder.deletingLastPathComponent().deletingLastPathComponent())
  }
  let initial = MembershipOrders(files: files)
  await #expect(throws: ReaderError.self) { try await initial.submit(order, api: api) }
  let reopened = MembershipOrders(files: files)
  let pending = try reopened.pending()
  if scenario == "priceChanged" {
    #expect(pending == nil)
    return
  }
  #expect(pending == order)
  await #expect(throws: ReaderError.self) { try await reopened.submit(other, api: api) }
  if scenario == "overcharge" {
    #expect(await stub.all().count == 1)
    #expect(try reopened.pending() == order)
    return
  }
  if scenario == "retry" {
    let retried = try await reopened.submit(order, api: api)
    #expect(retried.matches(order))
  } else {
    let later: MembershipWallet = try Wire.decode(from: sampleWallet(receipts: bill(order)))
    #expect(try reopened.reconcile(with: later) == nil)
  }
  #expect(try reopened.pending() == nil)
  let calls = await stub.all()
  #expect(calls.count == (scenario == "retry" ? 3 : 2))
  #expect(calls.allSatisfy { $0.httpBody == calls.first?.httpBody })
}
