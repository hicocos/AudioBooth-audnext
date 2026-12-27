import Foundation

/// Safe to display. Passwords, session cookies and token material never enter
/// the SwiftUI account list. Device registrations are stored separately.
struct ReaderProfile: Codable, Identifiable, Sendable, Equatable {
  let site: String
  let userId: ReaderID
  let deviceId: ReaderID
  var username: String
  var label: String
  var activeUntil: Date?

  var id: String { ReaderIdentity.key(site: site, userId: userId, deviceId: deviceId) }
  var hasSession: Bool { (activeUntil ?? .distantPast) > Date() }
  var localHTTP: Bool { site.hasPrefix("http://") }
}

extension ReaderIdentity {
  static func key(site: String, userId: ReaderID, deviceId: ReaderID) -> String {
    let account = Wire.digest(Data("\(site)\n\(userId)".utf8))
    return Wire.digest(Data("\(account)\n\(deviceId)".utf8))
  }
}

extension RememberedLogin {
  var id: String { ReaderIdentity.key(site: site, userId: userId, deviceId: deviceId) }
  var valid: Bool {
    expiresAt > Date() && Credentials.valid(refresh) && (try? Origin(site).value) == site
      && !deviceId.isEmpty && !userId.isEmpty
  }

  static func read(from store: any SecureStore) throws -> Self? {
    try AccountVault(store: store).current()
  }
}

/// One Keychain record makes a switch atomic. A single-use refresh token is
/// removed before transport, and a late reply cannot select a different user.
struct AccountVault: Sendable {
  private struct Ledger: Codable {
    var profiles: [ReaderProfile] = []
    var sessions: [String: RememberedLogin] = [:]
    var selected: String?
  }

  private static let lock = NSLock()
  let store: any SecureStore

  private func read() throws -> Ledger {
    guard let data = try store.read(RememberedLogin.storageKey) else { return Ledger() }
    if let old = try? Wire.decode(RememberedLogin.self, from: data) {
      guard old.valid else { return Ledger() }
      let profile = ReaderProfile(
        site: old.site,
        userId: old.userId,
        deviceId: old.deviceId,
        username: "",
        label: old.site,
        activeUntil: old.expiresAt
      )
      return Ledger(profiles: [profile], sessions: [old.id: old], selected: old.id)
    }
    guard var ledger = try? Wire.decode(Ledger.self, from: data),
      Set(ledger.profiles.map(\.id)).count == ledger.profiles.count,
      ledger.profiles.allSatisfy({
        !$0.userId.isEmpty && !$0.deviceId.isEmpty && (try? Origin($0.site).value) == $0.site
      })
    else { throw ReaderError.storage }
    let profiles = Set(ledger.profiles.map(\.id))
    ledger.sessions = ledger.sessions.filter { profiles.contains($0.key) && $0.key == $0.value.id && $0.value.valid }
    for i in ledger.profiles.indices {
      ledger.profiles[i].activeUntil = ledger.sessions[ledger.profiles[i].id]?.expiresAt
    }
    return ledger
  }

  private func write(_ ledger: Ledger) throws {
    try store.write(ledger.profiles.isEmpty ? nil : Wire.encode(ledger), for: RememberedLogin.storageKey)
  }

  func current() throws -> RememberedLogin? {
    try Self.lock.withLock {
      let ledger = try read()
      return ledger.selected.flatMap { ledger.sessions[$0] }
    }
  }

  func profiles() throws -> [ReaderProfile] {
    try Self.lock.withLock { try read().profiles }
  }

  func signedIn(_ login: RememberedLogin, username: String, keep: Bool) throws {
    try Self.lock.withLock {
      var ledger = try read()
      let previous = ledger.profiles.first { $0.id == login.id }
      ledger.profiles.removeAll { $0.id == login.id }
      ledger.selected = nil
      ledger.sessions[login.id] = nil
      if keep {
        guard login.valid else { throw ReaderError.invalidSession }
        ledger.profiles.insert(
          ReaderProfile(
            site: login.site,
            userId: login.userId,
            deviceId: login.deviceId,
            username: username,
            label: previous?.label ?? login.site,
            activeUntil: login.expiresAt
          ),
          at: 0
        )
        ledger.sessions[login.id] = login
        ledger.selected = login.id
      }
      try write(ledger)
    }
  }

  func update(_ id: String, username: String, label: String) throws {
    try Self.lock.withLock {
      var ledger = try read()
      guard let index = ledger.profiles.firstIndex(where: { $0.id == id }),
        ledger.profiles[index].username != username || ledger.profiles[index].label != label
      else { return }
      ledger.profiles[index].username = username
      ledger.profiles[index].label = label
      try write(ledger)
    }
  }

  func consume(_ login: RememberedLogin) throws {
    try Self.lock.withLock {
      var ledger = try read()
      guard ledger.selected == login.id, ledger.sessions[login.id]?.refresh == login.refresh else {
        throw ReaderError.loginRequired
      }
      ledger.sessions[login.id] = nil
      try write(ledger)
    }
  }

  func rotated(_ login: RememberedLogin) throws {
    try Self.lock.withLock {
      var ledger = try read()
      guard ledger.selected == login.id, ledger.sessions[login.id] == nil, login.valid,
        ledger.profiles.contains(where: { $0.id == login.id })
      else { throw ReaderError.loginRequired }
      ledger.sessions[login.id] = login
      try write(ledger)
    }
  }

  @discardableResult
  func select(_ id: String) throws -> Bool {
    try Self.lock.withLock {
      var ledger = try read()
      guard let index = ledger.profiles.firstIndex(where: { $0.id == id }), ledger.sessions[id] != nil else {
        return false
      }
      ledger.selected = id
      let profile = ledger.profiles.remove(at: index)
      ledger.profiles.insert(profile, at: 0)
      try write(ledger)
      return true
    }
  }

  /// A successful password reset invalidates all of this account's
  /// sessions on the server. Keep registrations and offline data.
  func passwordReset(at origin: Origin, username: String) throws {
    try Self.lock.withLock {
      var ledger = try read()
      let stale = ledger.profiles.filter {
        $0.site == origin.value && $0.username.caseInsensitiveCompare(username) == .orderedSame
      }
      guard !stale.isEmpty else { return }
      for profile in stale {
        if ledger.selected == profile.id { ledger.selected = nil }
        ledger.sessions[profile.id] = nil
      }
      try write(ledger)
    }
  }

  func leave(_ id: String, retainLogin: Bool = false, removeProfile: Bool = false) throws {
    try Self.lock.withLock {
      var ledger = try read()
      if ledger.selected == id { ledger.selected = nil }
      if !retainLogin || removeProfile { ledger.sessions[id] = nil }
      if removeProfile { ledger.profiles.removeAll { $0.id == id } }
      try write(ledger)
    }
  }
}
