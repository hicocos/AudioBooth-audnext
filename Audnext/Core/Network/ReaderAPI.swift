import Foundation

/// Never enqueue live state in the durable listening journal.
enum ReaderPresence: String, Sendable {
  case foreground, playing
  case backgroundPlaying = "background_playing"
  case idle

  init(visible: Bool, playing: Bool) {
    self = playing ? (visible ? .playing : .backgroundPlaying) : (visible ? .foreground : .idle)
  }

  var interval: Duration? {
    switch self {
    case .foreground: .seconds(60)
    case .playing, .backgroundPlaying: .seconds(30)
    case .idle: nil
    }
  }
}

/// A client belongs to exactly one login. Concurrent 401 responses wait for
/// the same rotation, including late replies that used the previous cookie.
actor ReaderAPI {
  nonisolated let identity: ReaderIdentity
  nonisolated let cache: LibraryCache
  private(set) var bookRevocations: [ReaderID: ReaderID] = [:]
  private var denied: (@MainActor @Sendable (ReaderID) -> Void)?

  func onDenied(_ handler: @escaping @MainActor @Sendable (ReaderID) -> Void) {
    denied = handler
  }

  func forgetAlbum(_ id: ReaderID) async {
    guard !loggingOut else { return }
    bookRevocations[id] = ReaderID()
    await cache.discardAlbum(id)
    await denied?(id)
  }
  enum SignOutReason: Sendable { case expired, passwordChanged }
  nonisolated let expiration: AsyncStream<SignOutReason>
  private let expirationSignal: AsyncStream<SignOutReason>.Continuation
  private let site: Site
  private let remember: Bool
  private var tokens: Credentials?
  private var waitingForNetwork: RememberedLogin?
  private var rotation: Task<Credentials, Error>?
  private var loggingOut = false
  private var connected = true

  func setConnectivity(_ available: Bool) { connected = available }

  init(site: Site, tokens: Credentials, remember: Bool, cacheRoot: URL? = nil) {
    self.site = site
    self.tokens = tokens
    self.remember = remember
    identity = tokens.identity
    cache = LibraryCache(identity: tokens.identity, root: cacheRoot)
    (expiration, expirationSignal) = AsyncStream.makeStream()
  }

  /// A cold offline launch can read valid grants for a remembered identity,
  /// but has no access cookie. Only a successful, identity-checked rotation
  /// can turn it into an authenticated network session.
  init(offline site: Site, saved: RememberedLogin) throws {
    guard saved.site == site.origin.value, saved.expiresAt > Date() else { throw ReaderError.loginRequired }
    self.site = site
    remember = true
    waitingForNetwork = saved
    connected = false
    identity = ReaderIdentity(origin: site.origin, userId: saved.userId, deviceId: saved.deviceId)
    cache = LibraryCache(identity: identity)
    (expiration, expirationSignal) = AsyncStream.makeStream()
  }

  func reconnect() async throws {
    guard !loggingOut else { throw ReaderError.loginRequired }
    if let saved = waitingForNetwork {
      _ = try await rotate(saved)
      waitingForNetwork = nil
    }
    connected = true
  }

  private func invalidate(_ reason: SignOutReason = .expired) {
    tokens = nil
    waitingForNetwork = nil
    if remember { try? AccountVault(store: site.store).leave(identity.deviceKey) }
    expirationSignal.yield(reason)
    expirationSignal.finish()
  }

  func changePassword(_ change: PasswordChange) async throws {
    try await perform(Request(.post, "me/password", body: Wire.encode(change), status: 204))
    // The site has revoked every login. A pending rotation must not be
    // allowed to repopulate this device's keychain after invalidation.
    loggingOut = true
    await cache.clear(closing: true)
    if let rotation { _ = try? await rotation.value }
    invalidate(.passwordChanged)
  }

  private func rotate(_ saved: RememberedLogin) async throws -> Credentials {
    if let rotation { return try await rotation.value }
    let task = Task {
      defer { rotation = nil }
      do {
        let refreshed = try await site.rotate(saved, remember: remember)
        tokens = refreshed
        return refreshed
      } catch {
        invalidate()
        throw ReaderError.loginRequired
      }
    }
    rotation = task
    return try await task.value
  }

  private func authorized(rejected: String? = nil, margin: TimeInterval = 45) async throws -> Credentials {
    guard connected else { throw ReaderError.network }
    guard site.permitted else { throw ReaderError.localPaused }
    guard !loggingOut, let tokens else { throw ReaderError.loginRequired }
    if let rotation { return try await rotation.value }
    if tokens.access == rejected || (rejected == nil && tokens.expiresAt.timeIntervalSinceNow <= margin) {
      return try await rotate(tokens.saved)
    }
    return tokens
  }

  func deactivate() async throws {
    guard remember else { try await logout(); return }
    guard !loggingOut else { return }
    loggingOut = true
    await cache.clear(closing: true)
    if let rotation { _ = try? await rotation.value }
    defer {
      tokens = nil
      waitingForNetwork = nil
      expirationSignal.finish()
    }
    try AccountVault(store: site.store).leave(identity.deviceKey, retainLogin: true)
  }

  func logout() async throws {
    guard !loggingOut else { return }
    loggingOut = true
    await cache.clear(closing: true)
    defer {
      tokens = nil
      waitingForNetwork = nil
      expirationSignal.finish()
    }
    if let rotation { _ = try? await rotation.value }
    var current = tokens
    var cleared = true
    if remember {
      do { try AccountVault(store: site.store).leave(identity.deviceKey) } catch { cleared = false }
    }
    // Expired access cannot end a login. Rotate only in memory after the
    // persisted login is cleared, and never write the result back.
    if connected, let previous = current, previous.expiresAt.timeIntervalSinceNow <= 5,
      previous.saved.expiresAt > Date()
    {
      current = (try? await site.rotate(previous.saved, remember: false)) ?? previous
    }
    do {
      if let current {
        try await site.logout(cookie: current.cookie)
      } else if waitingForNetwork != nil {
        throw ReaderError.network
      }
    } catch {
      if !cleared { throw ReaderError.storage }
      throw error
    }
    guard cleared else { throw ReaderError.storage }
  }

  func response(_ request: Request) async throws -> Response {
    guard !request.path.hasPrefix("/api/v1/auth/") else { throw ReaderError.invalidSession }
    let previous = tokens?.access
    var current = try await authorized()
    for attempt in 0...1 {
      try Task.checkCancellation()
      guard !loggingOut else { throw ReaderError.loginRequired }
      let response = try await site.send(request, cookie: current.cookie)
      guard !loggingOut, tokens != nil else { throw ReaderError.loginRequired }
      if response.status != 401 { return response }
      guard attempt == 0, previous == current.access else {
        if tokens?.access == current.access { invalidate() }
        throw ReaderError.loginRequired
      }
      current = try await authorized(rejected: current.access)
    }
    throw ReaderError.loginRequired
  }

  func data(_ request: Request) async throws -> Data {
    try await response(request).check(request.status)
  }

  func send<T: Decodable & Sendable>(_ request: Request) async throws -> T {
    try Wire.decode(from: await data(request))
  }

  // Callers construct a single immutable request before retrying. This is
  // used only for operations with a server-supported idempotency key.
  func idempotent<T: Decodable & Sendable>(_ request: Request) async throws -> T {
    guard request.key != nil else { throw ReaderError.invalidResponse }
    do { return try await send(request) } catch let failure as ReaderError where failure.canRetry {
      try await Task.sleep(for: .milliseconds(450))
      return try await send(request)
    }
  }

  func get<T: Decodable & Sendable>(_ path: String, query: [String: String] = [:]) async throws -> T {
    try await send(Request(.get, path, query: query))
  }

  func perform(_ request: Request) async throws {
    _ = try await data(request)
  }

  func reportPresence(_ state: ReaderPresence) async {
    guard !Task.isCancelled, connected, !loggingOut, site.permitted else { return }
    let query = ["client": "ios", "state": state.rawValue]
    try? await perform(Request(.put, "me/presence", query: query, status: 204))
  }
}

struct MediaAccess: Sendable {
  let url: URL
  let cookieValue: String
  let expiresAt: Date
  let path: String
  let local: LocalConnection?
}

extension ReaderAPI {
  func mediaAccess(_ slice: MediaSlice, replacing old: MediaAccess? = nil) async throws -> MediaAccess {
    try slice.resource.validatePath(version: slice.version)
    let url = try identity.origin.url(path: slice.resource.url)
    let credentials = try await authorized(rejected: old?.cookieValue)
    return MediaAccess(
      url: url,
      cookieValue: credentials.access,
      expiresAt: credentials.expiresAt,
      path: "/api/v1/media/\(slice.version)/",
      local: site.approval?.current(for: identity.origin)
    )
  }
}
