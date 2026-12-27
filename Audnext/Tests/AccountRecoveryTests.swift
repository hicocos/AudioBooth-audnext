import Foundation
import Testing

@testable import AudnextCore

private func codeOffer(_ id: ReaderID, permanent: Bool = false, expired: Bool = false) -> Data {
  let date = expired ? "2000-02-01T00:00:00Z" : "2099-02-01T00:00:00Z"
  let term =
    permanent
    ? #""days":null,"membership_expires_at":null"# : #""days":7,"membership_expires_at":"2099-02-09T00:00:00.123456Z""#
  return Data(
    """
    {"preview_id":"\(id)","valid_until":"\(date)","previous_expiry":"2099-02-02T00:00:00.123456Z",\(term)}
    """.utf8
  )
}

private func codeReceipt(permanent: Bool = false) -> Data {
  let term =
    permanent
    ? #""days":null,"membership_expires_at":null"# : #""days":7,"membership_expires_at":"2099-02-09T00:00:00.123456Z""#
  return Data(
    """
    {"redeemed_at":"2099-01-31T23:59:58Z","previous_expiry":"2099-02-02T00:00:00.123456Z",\(term)}
    """.utf8
  )
}

@Test(arguments: [true, false])
@MainActor func voucherPasswordProofIsSeparateFromAReaderSession(signedIn: Bool) async throws {
  let id = ReaderID()
  let stub = Stub { request, count in
    let path = request.url?.path ?? ""
    let base = signedIn ? "/api/v1/me/" : "/api/v1/auth/"
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
    #expect((request.value(forHTTPHeaderField: "Cookie") != nil) == signedIn)
    #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == nil)
    let raw = try #require(request.httpBody)
    let payload = try #require(JSONSerialization.jsonObject(with: raw) as? [String: String])
    var fields = signedIn ? [:] : ["username": "alice", "password": " passphrase "]
    if path == base + "renewal-code/preview" {
      fields["code"] = "R-2345ABCD6789"
      #expect(payload == fields)
      return Response(200, data: codeOffer(id, permanent: signedIn))
    }
    #expect(path == base + "renewal-code/confirm")
    fields["preview_id"] = id.description
    #expect(payload == fields)
    if count == 1 { throw ReaderError.network }
    return Response(200, data: codeReceipt(permanent: signedIn))
  }
  let store = MemoryStore()
  let site = Site(origin: Fixture.origin, store: store, transport: stub)
  let api = signedIn ? try Fixture.client(stub) : nil
  let access = try MembershipAccess(site: site, username: " alice ", api: api)
  let code = try RenewalCode(" r-2345 aBcD-6789\n")
  #expect(code.ending == "6789")
  let order = try await access.preview(code, password: " passphrase ")
  #expect(try access.pending() == nil)
  #expect(await stub.all().count == 1)
  let wrong = try MembershipAccess(site: site, username: "bob")
  await #expect(throws: ReaderError.invalidSession) { try await wrong.confirm(order, password: "other") }
  #expect(await stub.all().count == 1)
  await #expect(throws: ReaderError.network) { try await access.confirm(order, password: " passphrase ") }
  let reopened = try MembershipAccess(site: site, username: "alice", api: api)
  let differentCase = try MembershipAccess(site: site, username: "Alice", api: api)
  #expect(try differentCase.pending() == order)
  let saved = try #require(try reopened.pending())
  #expect(saved == order)
  #expect(try wrong.pending() == nil)
  let persisted = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
  for secret in ["alice", "passphrase", "R-2345"] { #expect(!persisted.contains(secret)) }
  await #expect(throws: ReaderError.self) { try await reopened.preview(code, password: " passphrase ") }
  #expect(await stub.all().count == 2)
  let result = try await reopened.confirm(saved, password: " passphrase ")
  #expect(result.spent == nil && (result.expires == nil) == signedIn)
  let requests = await stub.all()
  #expect(requests.count == 3 && requests[1].httpBody == requests[2].httpBody)
  #expect(try reopened.pending() == nil)
}

@Test func vouchersRejectMalformedCodesAndMismatchedOrMissingTerms() throws {
  for value in ["", "ABCD23456789", "R-123456789ABC", "R-A234I6789BCD", "R-23456789ABCO", "R-23456789ABCＤ", "R-Abcd"] {
    #expect(throws: ReaderError.self) { try RenewalCode(value) }
  }
  let offer = try RenewalOffer.read(codeOffer(ReaderID()))
  #expect(throws: ReaderError.invalidResponse) { try offer.validateReceipt(codeReceipt(permanent: true)) }
  let missing = String(decoding: codeOffer(ReaderID(), permanent: true), as: UTF8.self)
    .replacingOccurrences(of: #","days":null"#, with: "")
  #expect(throws: ReaderError.invalidResponse) { try RenewalOffer.read(Data(missing.utf8)) }
  let invalid = String(decoding: codeOffer(ReaderID()), as: UTF8.self)
    .replacingOccurrences(of: "2099-02-09", with: "2099-02-08")
  #expect(throws: ReaderError.invalidResponse) { try RenewalOffer.read(Data(invalid.utf8)) }
}

@Test @MainActor func passwordRenewalsKeepTheOriginalMaxPriceUntilAnAuthenticatedReceipt() async throws {
  let wallet: MembershipWallet = try Wire.decode(from: sampleWallet(status: "grace"))
  let order = try #require(MembershipOrder(3, wallet: wallet))
  let stub = Stub { request, count in
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.httpMethod == "POST")
    let raw = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect(body["username"] as? String == "alice" && body["password"] as? String == "pass")
    if request.url?.path == "/api/v1/auth/membership-points" {
      #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == nil && body.count == 2)
      return Response(200, data: sampleWallet(status: "grace"))
    }
    #expect(request.url?.path == "/api/v1/auth/renew-membership")
    #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == order.id.description)
    #expect(body["days"] as? Int == 3 && body["max_points"] as? Int == 9 && body.count == 4)
    if count == 1 { throw ReaderError.network }
    return Response(
      200,
      data: Data(
        """
        {"idempotency_key":"\(order.id)","kind":"renew","days":3,"delta":-9,
        "balance_after":491,"created_at":"2099-03-01T00:00:00Z","membership_expires_at":"2099-03-04T00:00:00Z"}
        """.utf8
      )
    )
  }
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let access = try MembershipAccess(site: site, username: "alice")
  let balance = try await access.wallet(password: "pass")
  #expect(balance.balance == 500 && balance.membershipStatus == .grace)
  let approved = try access.points(order)
  #expect(try access.pending() == nil)
  #expect(await stub.all().count == 1)
  await #expect(throws: ReaderError.network) { try await access.confirm(approved, password: "pass") }
  let next = try MembershipAccess(site: site, username: "alice")
  #expect(try next.pending() == approved)
  let second = try next.points(#require(MembershipOrder(3, wallet: balance)))
  await #expect(throws: ReaderError.self) { try await next.confirm(second, password: "pass") }
  let receipt = try await next.confirm(approved, password: "pass")
  #expect(receipt.spent == 9 && receipt.balance == 491 && receipt.expires != nil)
  #expect(try next.pending() == nil)
  #expect(await stub.all().count == 3)
}

@Test func passwordRecoveryUsesOnlyTheRecoveryProofAndRetiresMatchingRememberedSessions() async throws {
  let valid = String(repeating: "X", count: 41) + "_-"
  let pwd = "9charpass"
  for password in ["short123", "secret123\n", "password国"] {
    #expect(throws: ReaderError.self) {
      try PasswordRecovery(username: "alice", code: valid, password: password, confirmation: password)
    }
  }
  #expect(throws: ReaderError.self) {
    try PasswordRecovery(username: "alice", code: valid, password: pwd, confirmation: pwd + " ")
  }
  #expect(throws: ReaderError.self) {
    try PasswordRecovery(username: "alice", code: valid + "!", password: pwd, confirmation: pwd)
  }
  let action = try PasswordRecovery(username: " alice ", code: " " + valid + "\n", password: pwd, confirmation: pwd)
  let proof = VerificationProof(lotNumber: "abc", captchaOutput: "xyz", passToken: "token", genTime: "1770000000")
  let stub = Stub { request, count in
    #expect(request.httpMethod == "POST" && request.url?.path == "/api/v1/auth/recover")
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.value(forHTTPHeaderField: "Origin") == Fixture.origin.value)
    let raw = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect(body["username"] as? String == "alice" && body["password"] as? String == pwd)
    #expect(body["code"] as? String == valid)
    if count == 1 {
      #expect(body["geetest"] == nil)
      return Response(403, data: Data(#"{"code":"GEETEST_REQUIRED"}"#.utf8))
    }
    let sent = try #require(body["geetest"] as? [String: String])
    #expect(sent["pass_token"] == "token")
    return Response(204)
  }
  let store = MemoryStore()
  let vault = AccountVault(store: store)
  let alice = try Credentials(Fixture.auth(), origin: Fixture.origin).saved
  let other = try Credentials(Fixture.auth(user: ReaderID()), origin: Fixture.origin).saved
  try vault.signedIn(other, username: "bob", keep: true)
  try vault.signedIn(alice, username: "alice", keep: true)
  let site = Site(origin: Fixture.origin, store: store, transport: stub)
  await #expect(throws: ReaderError.server(403, "GEETEST_REQUIRED")) { try await action.submit(to: site) }
  #expect(try vault.current()?.id == alice.id)
  try await action.submit(to: site, proof: proof)
  #expect(try vault.current() == nil)
  #expect(try vault.profiles().count == 2)
  #expect(try !vault.select(alice.id))
  #expect(try vault.select(other.id))
  #expect(await stub.all().count == 2)
}

@Test @MainActor func expiredPreviewAndChangedQuoteCannotSpendAnything() async throws {
  let id = ReaderID()
  let stub = Stub { request, count in
    if request.url?.path.hasSuffix("/preview") == true {
      return Response(200, data: codeOffer(id, expired: count == 1))
    }
    return Response(409, data: Data(#"{"code":"RENEWAL_PREVIEW_CHANGED"}"#.utf8))
  }
  let site = Site(origin: Fixture.origin, store: MemoryStore(), transport: stub)
  let flow = try MembershipAccess(site: site, username: "alice")
  let code = try RenewalCode("R-23456789ABCD")
  await #expect(throws: ReaderError.server(409, "RENEWAL_PREVIEW_CHANGED")) {
    try await flow.preview(code, password: "a")
  }
  #expect(await stub.all().count == 1)
  let offer = try await flow.preview(code, password: "a")
  await #expect(throws: ReaderError.server(409, "RENEWAL_PREVIEW_CHANGED")) {
    try await flow.confirm(offer, password: "a")
  }
  #expect(try flow.pending() == nil)
  #expect(await stub.all().count == 3)
}
