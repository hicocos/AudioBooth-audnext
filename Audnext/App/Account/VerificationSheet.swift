import SwiftUI
@preconcurrency import WebKit

struct LoginChallenge: Identifiable {
  let id = ReaderID()
  let html: String

  init(site: Site, rules: VerificationRules, scene: VerificationScene = .login) async throws {
    let challenge = try await site.challenge(for: rules, scene: scene)
    var options: [String: Any] = [
      "captchaId": challenge.captchaId, "product": "bind", "protocol": "https://",
      "timeout": rules.timeoutMs, "hideSuccess": challenge.mode == "invisible" || rules.hideSuccess,
      "mask": ["outside": rules.outsideClose],
    ]
    if rules.language != "auto" { options["language"] = rules.language }
    if challenge.mode != "smart" { options["riskType"] = challenge.riskType }
    let config = try JSONSerialization.data(withJSONObject: ["options": options, "mode": challenge.mode])
    guard let url = Bundle.main.url(forResource: "Verification", withExtension: "html") else {
      throw ReaderError.explanation("验证组件不可用。")
    }
    html = try String(contentsOf: url, encoding: .utf8)
      .replacingOccurrences(of: "__PUBLIC_OPTIONS__", with: config.base64EncodedString())
  }
}

struct VerificationSheet: View {
  let challenge: LoginChallenge
  let complete: (Result<VerificationProof, Error>) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      VerificationView(html: challenge.html) { result in
        dismiss()
        complete(result)
      }
      .navigationTitle("人机验证")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

/// Only the four fields of a Geetest result can leave this temporary page.
/// No script message bridge, cookie synchronization or arbitrary navigation.
private struct VerificationView: UIViewRepresentable {
  let html: String
  let complete: (Result<VerificationProof, Error>) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(complete) }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let web = WKWebView(frame: .zero, configuration: configuration)
    web.navigationDelegate = context.coordinator
    web.loadHTMLString(html, baseURL: nil)
    context.coordinator.watch(web)
    return web
  }

  func updateUIView(_ uiView: WKWebView, context: Context) {}

  static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
    coordinator.watcher?.cancel()
    web.navigationDelegate = nil
    web.stopLoading()
  }

  @MainActor
  final class Coordinator: NSObject, WKNavigationDelegate {
    let complete: (Result<VerificationProof, Error>) -> Void
    var watcher: Task<Void, Never>?

    init(_ complete: @escaping (Result<VerificationProof, Error>) -> Void) { self.complete = complete }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
      let url = action.request.url?.absoluteString ?? ""
      decisionHandler(action.targetFrame != nil && ["about:blank", "about:srcdoc"].contains(url) ? .allow : .cancel)
    }

    func watch(_ web: WKWebView) {
      watcher = Task { [weak self, weak web] in
        do {
          let deadline = ContinuousClock.now.advanced(by: .seconds(120))
          while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(240))
            guard let web else { return }
            let value = try await web.evaluateJavaScript("JSON.stringify(window.audnextResponse || null)")
            try Task.checkCancellation()
            guard let string = value as? String, string != "null" else { continue }
            guard string.utf8.count <= 32_768, string.first == "{" else {
              throw ReaderError.explanation("未完成人机验证，请重试。")
            }
            let proof = try Wire.decode(VerificationProof.self, from: Data(string.utf8))
            try proof.validate()
            self?.complete(.success(proof))
            return
          }
          throw ReaderError.explanation("验证已超时，请重新登录。")
        } catch {
          if !Task.isCancelled { self?.complete(.failure(error)) }
        }
      }
    }
  }
}
