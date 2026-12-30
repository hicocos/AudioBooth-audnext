import Foundation

struct SiteRules: Codable, Sendable {
  let name: String
  let announcement: String?
  let setupRequired: Bool
  let maintenance: Bool
  let webPlayback: Bool
  let webDownload: Bool?
  let recentItemSort: Bool?
  let collectionTracks: Bool?
  let trackFavorites: Bool?
  let siteMessages: Bool?
  let bookRequests: Bool?
  let telegramService: String?
  let telegramBot: String?
  let geetest: VerificationRules?
  var registration: String? = nil
  var registrationEmailRequired: Bool? = nil
  var presenceState: Bool? = nil
  var collectionGroupMoves: Bool? = nil

  var canRegister: Bool { registration == "open" || registration == "invite" }

  var bot: String? {
    guard let username = telegramService ?? telegramBot, (1...64).contains(username.utf8.count),
      username.utf8.allSatisfy({ $0.isTokenByte && $0 != 45 })
    else { return nil }
    return username
  }

  func check() throws {
    if setupRequired { throw ReaderError.explanation("请先在网页端完成站点初始化。") }
    if maintenance { throw ReaderError.server(503, "SITE_MAINTENANCE") }
  }
}

enum VerificationScene: String, Sendable {
  case login, avatar, join, checkin, recover
  case registrationCode = "registration_code"
}

struct VerificationRules: Codable, Sendable {
  struct Scenes: Codable, Sendable {
    let login: Challenge?
    var recover: Challenge? = nil
    var avatar: Challenge? = nil
    var checkin: Challenge? = nil
    var join: Challenge? = nil
    var registrationCode: Challenge? = nil

    subscript(_ scene: VerificationScene) -> Challenge? {
      switch scene {
      case .login: login
      case .recover: recover
      case .avatar: avatar
      case .checkin: checkin
      case .join: join
      case .registrationCode: registrationCode
      }
    }
  }
  struct Challenge: Codable, Sendable {
    let mode: String
    let captchaId: String
    let riskType: String?
    let after: Int?
  }
  let language: String
  let timeoutMs: Int
  let hideSuccess: Bool
  let outsideClose: Bool
  let scenes: Scenes
}

struct VerificationProof: Codable, Sendable {
  let lotNumber: String
  let captchaOutput: String
  let passToken: String
  let genTime: String

  func validate() throws {
    for (value, limit) in [(lotNumber, 128), (captchaOutput, 16_384), (passToken, 2_048)] {
      guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        value.utf8.count <= limit, value.rangeOfCharacter(from: .controlCharacters) == nil
      else { throw ReaderError.invalidResponse }
    }
    guard genTime.utf8.count == 10, genTime.utf8.allSatisfy({ (48...57).contains($0) })
    else { throw ReaderError.invalidResponse }
  }
}

struct LoginForm: Encodable, Sendable {
  struct Telegram: Encodable, Sendable {
    let code: String

    init(_ raw: String) throws {
      let normalized = raw.filter { !$0.isWhitespace && $0 != "-" }
      let alphabet = "23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjklmnpqrstuvwxyz"
      guard normalized.utf8.count == 12, normalized.allSatisfy({ $0.isASCII && alphabet.contains($0) })
      else { throw ReaderError.explanation("请填写 12 位 Telegram 绑定码。") }
      code = normalized.uppercased()
    }
  }
  let username: String
  let password: String
  let deviceId: ReaderID?
  let transport = "web"
  let deviceName = "Audnext iPhone"
  let telegram: Telegram?
  let geetest: VerificationProof?

  init(username: String, password: String, device: ReaderID?, code: String?, proof: VerificationProof?) throws {
    self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...128).contains(self.username.count), (1...1024).contains(password.count),
      !self.username.contains("\0"), !password.contains("\0")
    else { throw ReaderError.explanation("请输入有效的账号和密码。") }
    self.password = password
    deviceId = device
    telegram = try code.map(Telegram.init)
    try proof?.validate()
    geetest = proof
  }
}

struct Site: Sendable {
  let origin: Origin
  let transport: any Transport
  let store: any SecureStore

  let approval: LocalApproval?

  init(origin: Origin, store: any SecureStore, transport: (any Transport)? = nil, approval: LocalApproval? = nil) {
    self.origin = origin
    self.store = store
    self.approval = approval
    self.transport = transport ?? SiteTransport(origin: origin, approval: approval)
  }

  var permitted: Bool { !origin.isLocalHTTP || approval?.current(for: origin)?.valid == true }

  func send(_ request: Request, cookie: String?) async throws -> Response {
    let permission = approval?.current(for: origin)
    guard !origin.isLocalHTTP || permission?.valid == true else { throw ReaderError.localPaused }
    let result = try await transport.send(request.make(origin: origin, cookie: cookie))
    guard permission?.valid != false else { throw ReaderError.localPaused }
    return result
  }

  func rules() async throws -> SiteRules {
    let request = Request(.get, "site")
    let response = try await send(request, cookie: nil)
    let rules = try Wire.decode(SiteRules.self, from: response.check(200))
    try rules.check()
    return rules
  }

  func challenge(
    for rules: VerificationRules,
    scene: VerificationScene = .login
  ) async throws -> VerificationRules.Challenge {
    guard let login = rules.scenes[scene], login.captchaId.count == 32,
      login.captchaId.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      (3000...15000).contains(rules.timeoutMs),
      ["auto", "zho", "zho-tw", "zho-hk", "eng", "jpn", "kor"].contains(rules.language)
    else { throw ReaderError.invalidResponse }
    if login.mode == "smart" { return login }
    guard login.mode == "slide" || login.mode == "invisible" else { throw ReaderError.invalidResponse }
    let request = Request(.post, "geetest/challenge", body: try Wire.encode(["scene": scene.rawValue]))
    let response = try await send(request, cookie: nil)
    let result = try Wire.decode(VerificationRules.Challenge.self, from: response.check(200))
    guard result.captchaId == login.captchaId, result.mode == login.mode, let risk = result.riskType,
      (1...4096).contains(risk.utf8.count)
    else { throw ReaderError.invalidResponse }
    return result
  }

  func login(
    username: String,
    password: String,
    code: String? = nil,
    proof: VerificationProof? = nil,
    newDevice: Bool = false,
    remember: Bool = true
  ) async throws -> ReaderAPI {
    let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
    let key = "device." + Wire.digest(Data("\(origin.value)\n\(account)".utf8))
    var device: ReaderID?
    if !newDevice, let data = try store.read(key) { device = try Wire.decode(ReaderID.self, from: data) }
    let form = try LoginForm(username: account, password: password, device: device, code: code, proof: proof)
    let request = Request(.post, "auth/login", body: try Wire.encode(form))
    let response = try await send(request, cookie: nil)
    let tokens: Credentials
    do {
      tokens = try await accept(response, device: device)
    } catch ReaderError.server(409, "STATE_CONFLICT", _) where device != nil {
      throw ReaderError.server(409, "DEVICE_CHANGED")
    }
    do {
      try store.write(Wire.encode(tokens.identity.deviceId), for: key)
      try AccountVault(store: store).signedIn(tokens.saved, username: account, keep: remember)
    } catch {
      try? await logout(cookie: tokens.cookie)
      throw ReaderError.storage
    }
    return ReaderAPI(site: self, tokens: tokens, remember: remember)
  }

  private func accept(_ response: Response, user: ReaderID? = nil, device: ReaderID?) async throws -> Credentials {
    do {
      return try Credentials(response, origin: origin, user: user, device: device)
    } catch {
      // A 200 response may already have created a usable server login.
      // Do not leave it active if the identity or refresh cookie is invalid.
      if let access = Credentials.issuedAccess(response, origin: origin) {
        let cleanup = Task { try await logout(cookie: access) }
        _ = try? await cleanup.value
      }
      throw error
    }
  }

  func restore(_ saved: RememberedLogin) async throws -> ReaderAPI {
    let tokens = try await rotate(saved, remember: true)
    return ReaderAPI(site: self, tokens: tokens, remember: true)
  }

  func rotate(_ saved: RememberedLogin, remember: Bool) async throws -> Credentials {
    guard origin.value == saved.site, saved.expiresAt > Date(), Credentials.valid(saved.refresh)
    else { throw ReaderError.loginRequired }
    guard permitted else { throw ReaderError.localPaused }
    let cookie = "\(origin.refreshCookieName)=\(saved.refresh)"
    let request = Request(.post, "auth/refresh")
    // This credential is single use. A lost response may mean the server
    // consumed it already. Clear it before sending, never replay on relaunch.
    if remember { try AccountVault(store: store).consume(saved) }
    let response = try await send(request, cookie: cookie)
    guard response.status != 401 else { throw ReaderError.loginRequired }
    let tokens = try await accept(response, user: saved.userId, device: saved.deviceId)
    if remember {
      do { try AccountVault(store: store).rotated(tokens.saved) } catch {
        try? await logout(cookie: tokens.cookie)
        throw ReaderError.storage
      }
    }
    return tokens
  }

  func logout(cookie: String) async throws {
    let request = Request(.post, "auth/logout")
    let response = try await send(request, cookie: cookie)
    _ = try response.check(204)
  }
}

/// An offline launch requires an unexpired remembered account, cached site
/// policy and at least one live grant. Bound only the public site probe.
/// Never cancel or race the single-use credential exchange to save time.
struct RestorePlan: Sendable {
  let rules: SiteRules
  let local: Bool
  let inventory: DownloadInventory

  static func load(
    site: Site,
    saved: RememberedLogin,
    reachable: Bool?,
    root: URL? = nil,
    grace: Duration = .seconds(4)
  ) async throws -> Self {
    guard saved.valid, site.origin.value == saved.site else { throw ReaderError.loginRequired }
    let identity = ReaderIdentity(origin: site.origin, userId: saved.userId, deviceId: saved.deviceId)
    let files = try DeviceFiles(identity: identity, root: root)
    let cached: SiteRules? = try? files.load("site.json")
    let canRead = cached?.webPlayback == true && cached?.webDownload != false
    let connected = reachable != false && site.permitted
    return try await withThrowingTaskGroup(of: SiteRules?.self) { group in
      if connected {
        group.addTask { try await site.rules() }
      }
      defer { group.cancelAll() }
      let inventory = try DownloadInventory(files: files, identity: identity)
      let canFallback = canRead && inventory.books.values.contains(where: \.valid)
      if connected {
        if canFallback {
          group.addTask {
            try await Task.sleep(for: grace)
            return nil
          }
        }
        do {
          let rules = try await group.next() ?? nil
          try Task.checkCancellation()
          if let rules { return Self(rules: rules, local: false, inventory: inventory) }
        } catch let error as ReaderError where canFallback && error.permitsOfflineFallback {
          try Task.checkCancellation()
        }
      }
      guard canFallback, let cached else {
        throw site.permitted ? ReaderError.network : ReaderError.localPaused
      }
      try cached.check()
      return Self(rules: cached, local: true, inventory: inventory)
    }
  }
}
