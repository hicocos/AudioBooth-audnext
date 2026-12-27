import SwiftUI

@main
@MainActor
struct AudnextApp: App {
  @State private var model = AppModel()
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      Group {
        if let reader = model.reader {
          ReaderTabs()
            .environment(reader)
            .id(reader.api.identity.deviceKey)
            .preferredColorScheme(
              reader.settings.theme == "dark" ? .dark : reader.settings.theme == "light" ? .light : nil
            )
            .task {
              await reader.start()
              for await _ in reader.api.expiration {
                guard !Task.isCancelled, model.reader === reader else { return }
                await model.signOut(expired: true)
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
          ZStack {
            Color.paper.ignoresSafeArea()
            VStack(spacing: 24) {
              Image("CloudMark").resizable().scaledToFit().frame(width: 92)
              ProgressView("正在连接站点…")
            }
          }
        } else {
          SignInScreen()
        }
      }
      .environment(model)
      .tint(Color.forest)
      .task { await model.start() }
    }
  }
}

@MainActor @Observable
final class AppModel {
  let store = KeychainStore()
  private(set) var reader: ReaderContext?
  private(set) var busy = false
  private(set) var restoring = true
  var lastSite: String = ""
  var problem: String?
  var retryRestore = false

  @ObservationIgnored private var didStart = false
  private static let signedOut = "audnext.signed-out"

  func start() async {
    guard !didStart else { return }
    didStart = true
    guard !UserDefaults.standard.bool(forKey: Self.signedOut) else {
      restoring = false
      return
    }
    await restore()
  }

  func restore() async {
    guard reader == nil, !busy, restoring || retryRestore else { return }
    restoring = true
    retryRestore = false
    busy = true
    problem = nil
    defer { restoring = false; busy = false }
    do {
      guard let saved = try RememberedLogin.read(from: store) else { return }
      lastSite = saved.site
      let site = Site(origin: try Origin(saved.site), store: store)
      let rules: SiteRules
      do {
        rules = try await site.rules()
      } catch ReaderError.network {
        let offline = try ReaderAPI(offline: site, saved: saved)
        let files = try DeviceFiles(identity: offline.identity)
        guard let cached: SiteRules = try files.load("site.json"),
          try !files.names(ending: OfflineBook.suffix).isEmpty
        else { throw ReaderError.network }
        try cached.check()
        let context = try ReaderContext(api: offline, site: site, rules: cached, offlineOnly: true)
        reader = context
        return
      }
      let api = try await site.restore(saved)
      try await install(api: api, site: site, rules: rules)
    } catch {
      retryRestore = (try? RememberedLogin.read(from: store)) != nil
      problem = ReaderError.message(error)
    }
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
  }

  private func install(api: ReaderAPI, site: Site, rules: SiteRules) async throws {
    do {
      reader = try ReaderContext(api: api, site: site, rules: rules)
      UserDefaults.standard.removeObject(forKey: Self.signedOut)
      problem = nil
      retryRestore = false
      lastSite = site.origin.value
    } catch {
      try? await api.logout()
      throw error
    }
  }

  func signOut(expired: Bool = false) async {
    guard let reader, !busy else { return }
    busy = true
    UserDefaults.standard.set(true, forKey: Self.signedOut)
    await reader.close()
    do {
      try await reader.api.logout()
      problem = expired ? ReaderError.loginRequired.errorDescription : nil
    } catch ReaderError.storage {
      problem = "已停用自动登录，但未能确认钥匙串清理结果。请在站点检查设备。"
    } catch {
      problem = "已离开本机账号，未能确认站点退出结果，请在站点检查设备。"
    }
    self.reader = nil
    busy = false
  }
}
