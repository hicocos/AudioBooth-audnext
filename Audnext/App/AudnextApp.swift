import SwiftUI

@main
@MainActor
struct AudnextApp: App {
  @State private var model = AppModel()
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      #if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
      SimulatorPreview(mode: ProcessInfo.processInfo.environment["AUDNEXT_SCREEN"] ?? "home")
        .environment(model)
        .tint(Color("Forest"))
      #else
      Group {
        if let reader = model.reader {
          ReaderTabs()
            .environment(reader)
            .id(reader.api.identity.deviceKey)
            .modifier(ReaderAppearance(settings: reader.settings, playerOpen: reader.tab == .player))
            .task { await reader.start() }
            .onChange(of: phase, initial: true) { _, current in
              reader.setVisible(current != .background)
            }
            .task {
              for await reason in reader.api.expiration {
                guard !Task.isCancelled, model.reader === reader else { return }
                await model.signOut(reason: reason)
              }
            }
            .onChange(of: phase) { _, current in
              if current == .background { reader.checkpoint() }
              if current == .active {
                reader.downloads.enterForeground()
                Task { await reader.refresh() }
              }
            }
            .disabled(model.busy)
            .overlay {
              if model.busy {
                ZStack {
                  Color.black.opacity(0.22).ignoresSafeArea()
                  ProgressView("正在保存进度并退出…")
                    .padding(25).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
              }
            }
        } else if model.restoring {
          RestoringScreen(identity: model.restoringIdentity).id(model.restoringIdentity?.deviceKey)
        } else {
          SignInScreen()
        }
      }
      .sheet(item: Binding(get: { model.network.prompt }, set: { model.network.prompt = $0 })) { request in
        LocalNetworkSheet(request: request).environment(model)
      }
      .sheet(item: Binding(get: { model.updates.offered }, set: { model.updates.offered = $0 })) { update in
        UpdateScreen(update: update).environment(model)
      }
      .environment(model)
      .tint(Color("Forest"))
      .task { await model.start() }
      .task(id: phase) {
        if phase == .active { await model.updates.check() }
      }
      #endif
    }
  }
}

@MainActor @Observable
final class AppModel {
  let updates = AppUpdates()
  let store = KeychainStore()
  let network = NetworkState()
  private(set) var reader: ReaderContext?
  private(set) var busy = false
  private(set) var restoring = true
  private(set) var restoringIdentity: ReaderIdentity?
  var lastSite: String = ""
  var problem: String?
  var retryRestore = false
  var suggestedUser = ""
  private(set) var profiles: [ReaderProfile] = []
  var vault: AccountVault { AccountVault(store: store) }

  func refreshProfiles() {
    do { profiles = try vault.profiles() } catch { problem = ReaderError.message(error) }
  }

  func switchAccount(to profile: ReaderProfile? = nil) async {
    guard !busy, profile?.id != reader?.api.identity.deviceKey || profile == nil else { return }
    busy = true
    problem = nil
    retryRestore = false
    UserDefaults.standard.set(true, forKey: Self.signedOut)
    if let reader {
      await reader.close()
      do { try await reader.api.deactivate() } catch { problem = ReaderError.message(error) }
      self.reader = nil
    }
    lastSite = profile?.site ?? ""
    suggestedUser = profile?.username ?? ""
    if let profile {
      do { retryRestore = try vault.select(profile.id) } catch { problem = ReaderError.message(error) }
    }
    refreshProfiles()
    busy = false
    if retryRestore { await restore() }
  }

  func removeProfile(_ profile: ReaderProfile) async {
    guard !busy else { return }
    if reader?.api.identity.deviceKey == profile.id { await signOut() }
    do {
      try vault.leave(profile.id, removeProfile: true)
      if let origin = try? Origin(profile.site) {
        let identity = ReaderIdentity(origin: origin, userId: profile.userId, deviceId: profile.deviceId)
        await LibraryCache(identity: identity).clear()
      }
      if lastSite == profile.site && (suggestedUser.isEmpty || suggestedUser == profile.username) {
        lastSite = ""
        suggestedUser = ""
      }
      retryRestore = reader == nil && (try? vault.current()) != nil
      refreshProfiles()
    } catch { problem = ReaderError.message(error) }
  }

  @ObservationIgnored private var didStart = false
  private static let signedOut = "audnext.signed-out"

  func start() async {
    guard !didStart else { return }
    didStart = true
    refreshProfiles()
    guard !UserDefaults.standard.bool(forKey: Self.signedOut) else {
      restoring = false
      return
    }
    await restore()
  }

  func restore() async {
    guard reader == nil, !busy, restoring || retryRestore else { return }
    let requested = retryRestore
    restoring = true
    retryRestore = false
    busy = true
    problem = nil
    defer { restoringIdentity = nil; restoring = false; busy = false }
    do {
      guard let saved = try RememberedLogin.read(from: store) else { return }
      lastSite = saved.site
      let site = self.site(at: try Origin(saved.site))
      if site.permitted {
        restoringIdentity = ReaderIdentity(origin: site.origin, userId: saved.userId, deviceId: saved.deviceId)
      }
      if requested && !site.permitted {
        retryRestore = true
        network.request(site.origin) { [weak self] in await self?.restore() }
        return
      }
      let plan = try await RestorePlan.load(site: site, saved: saved, reachable: network.online)
      if plan.local {
        let offline = try ReaderAPI(offline: site, saved: saved)
        reader = try ReaderContext(
          api: offline,
          site: site,
          rules: plan.rules,
          network: network,
          offlineOnly: true,
          inventory: plan.inventory
        )
        UserDefaults.standard.removeObject(forKey: Self.signedOut)
        return
      }
      let api = try await site.restore(saved)
      try await install(api: api, site: site, rules: plan.rules, inventory: plan.inventory)
    } catch {
      if let identity = restoringIdentity, (error as? ReaderError)?.removesPreview == true {
        await LibraryCache(identity: identity).clear()
      }
      retryRestore = (try? RememberedLogin.read(from: store)) != nil
      problem = ReaderError.message(error)
    }
  }

  func site(at origin: Origin) -> Site {
    Site(origin: origin, store: store, approval: origin.isLocalHTTP ? network.approval : nil)
  }

  func signIn(
    site: Site,
    rules: SiteRules,
    username: String,
    password: String,
    code: String?,
    proof: VerificationProof?,
    newDevice: Bool,
    remember: Bool
  ) async throws {
    guard !busy, reader == nil else { return }
    busy = true
    defer { busy = false }
    try rules.check()
    let api = try await site.login(
      username: username,
      password: password,
      code: code,
      proof: proof,
      newDevice: newDevice,
      remember: remember
    )
    try await install(api: api, site: site, rules: rules)
    refreshProfiles()
  }

  private func install(api: ReaderAPI, site: Site, rules: SiteRules, inventory: DownloadInventory? = nil) async throws {
    do {
      let snapshot: DownloadInventory
      if let inventory { snapshot = inventory } else { snapshot = try await DownloadInventory.load(for: api.identity) }
      reader = try ReaderContext(api: api, site: site, rules: rules, network: network, inventory: snapshot)
      UserDefaults.standard.removeObject(forKey: Self.signedOut)
      problem = nil
      retryRestore = false
      lastSite = site.origin.value
    } catch {
      try? await api.logout()
      throw error
    }
  }

  func signOut(reason: ReaderAPI.SignOutReason? = nil) async {
    guard let reader, !busy else { return }
    busy = true
    UserDefaults.standard.set(true, forKey: Self.signedOut)
    await reader.close()
    do {
      try await reader.api.logout()
      switch reason {
      case .expired: problem = ReaderError.loginRequired.errorDescription
      case .passwordChanged: problem = "密码已更新，请使用新密码重新登录。"
      case nil: problem = nil
      }
    } catch ReaderError.storage {
      problem = "已停用自动登录，但未能确认钥匙串清理结果。请在站点检查设备。"
    } catch {
      problem = "已离开本机账号，未能确认站点退出结果，请在站点检查设备。"
    }
    self.reader = nil
    suggestedUser = reason == .passwordChanged ? reader.library.account?.username ?? "" : ""
    refreshProfiles()
    busy = false
  }
}
