import Network
import Observation
import SwiftUI

/// NWPath exposes reachability and the transport, but not Android's stable
/// per-boot network handle. Keep HTTP consent only for the live path.
@MainActor @Observable
final class NetworkState {
  let approval = LocalApproval()
  private(set) var online: Bool?
  private(set) var wifi = false
  private(set) var unmetered = false
  private(set) var network: ReaderID?
  private(set) var approved: Origin?
  var prompt: ConnectionPrompt?
  @ObservationIgnored private let monitor = NWPathMonitor()
  @ObservationIgnored private var last: NWPath?
  @ObservationIgnored var changed: (@MainActor () -> Void)?

  var connectionDescription: String {
    guard let last, online != nil else { return "正在识别网络" }
    guard online == true else { return "当前离线" }
    let label =
      last.usesInterfaceType(.cellular)
      ? "移动网络"
      : last.usesInterfaceType(.wiredEthernet)
        ? "有线网络"
        : last.usesInterfaceType(.wifi) ? "Wi-Fi" : "已联网"
    if last.isConstrained { return label + " · 低数据模式" }
    return last.isExpensive && !last.usesInterfaceType(.cellular) ? label + " · 可能按流量计费" : label
  }

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      Task { @MainActor [weak self] in self?.accept(path) }
    }
    monitor.start(queue: DispatchQueue(label: "com.audnext.reader.path"))
  }

  private func accept(_ path: NWPath) {
    guard path != last else { return }
    last = path
    let reachable = path.status == .satisfied
    online = reachable
    wifi =
      reachable && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
      && !path.usesInterfaceType(.cellular)
    unmetered = reachable && !path.isExpensive && !path.isConstrained
    approved = nil
    network = wifi ? ReaderID() : nil
    approval.changed(to: network)
    changed?()
  }

  func request(_ origin: Origin, then action: @escaping @MainActor () async -> Void) {
    guard origin.isLocalHTTP, prompt == nil else { return }
    prompt = ConnectionPrompt(origin: origin, network: network, action: action)
  }

  func allow(_ request: ConnectionPrompt) throws {
    guard let target = network, request.network == target, monitor.currentPath == last else {
      throw ReaderError.localPaused
    }
    try approval.approve(request.origin, on: target)
    approved = request.origin
  }

  func pause() {
    approval.pause()
    approved = nil
    changed?()
  }
}

struct ConnectionPrompt: Identifiable {
  let id = ReaderID()
  let origin: Origin
  let network: ReaderID?
  let action: @MainActor () async -> Void
}

struct LocalNetworkSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let request: ConnectionPrompt
  @State private var consent = false
  @State private var problem: String?

  private var reachable: Bool { request.network != nil && model.network.network == request.network }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Label("未加密的局域网连接", systemImage: "exclamationmark.shield.fill")
            .font(.title2.bold()).foregroundStyle(Color.rust)
          Text(request.origin.value).textSelection(.enabled).font(.headline.monospaced())
          Text("HTTP 会明文传输密码、登录凭据和收听记录。同一网络中的其他人可能读取或篡改这些信息。建议优先使用 HTTPS。")
            .lineSpacing(5)
          if reachable {
            Toggle("我已核对 IP 和端口，当前是可信的私人网络", isOn: $consent)
            Text("仅对本次网络连接有效。切换网络、结束应用或手动暂停后需要重新确认。")
              .font(.footnote).foregroundStyle(Color.muted)
          } else {
            StatusLine("网络不可用或已发生变化。请连接家中的 Wi-Fi 或有线网络，再关闭此页并重试。")
          }
          if let problem { StatusLine(problem) }
          Button("继续连接") {
            do {
              try model.network.allow(request)
              dismiss()
              Task { await request.action() }
            } catch { problem = ReaderError.message(error) }
          }
          .buttonStyle(PrimaryButtonStyle()).disabled(!reachable || !consent)
        }.padding(24)
      }
      .readerPage("核对站点")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
  }
}
