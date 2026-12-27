import SwiftUI

struct ConnectionCheckScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var results: [ConnectionCheck: ConnectionCheck.Result] = [:]
  @State private var refresh = ReaderID()
  let item: ReaderID?

  private struct Input: Equatable {
    let refresh: ReaderID
    let network: ReaderID?
    let online: Bool
    let library: ReaderID?
  }

  private var input: Input {
    Input(
      refresh: refresh,
      network: reader.network.network,
      online: reader.online && !reader.requiresConsent && reader.network.online != false,
      library: reader.library.selectedLibrary
    )
  }

  var body: some View {
    let key = input
    List {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Text(reader.rules.name).font(.headline)
          Text(reader.site.origin.value).textSelection(.enabled).font(.subheadline).foregroundStyle(Color.muted)
          Text(reader.network.connectionDescription).font(.subheadline)
          if reader.site.origin.isLocalHTTP {
            Label(reader.requiresConsent ? "局域网连接已暂停" : "局域网 HTTP · 未加密", systemImage: "lock.open")
              .font(.caption).foregroundStyle(Color.rust)
          }
        }.padding(.vertical, 5)
        if !key.online {
          Button(reader.requiresConsent ? "重新确认局域网连接" : "重新连接站点") { Task { await reader.resumeNetwork() } }
            .disabled(reader.refreshing)
        }
      }
      Section {
        check(.site, title: "站点连接")
        check(.account, title: "当前账号")
        check(.playback, title: "书目授权")
        if key.online {
          Button("重新检查", systemImage: "arrow.clockwise") { refresh = ReaderID() }
            .disabled(results.count < ConnectionCheck.allCases.count)
        }
      } footer: {
        Text("只核对当前站点、登录和书库权限，不占用播放名额。实际播放还需要可用音源、设备解码和网络支持。")
      }
      Section("本机与同步") {
        let copies = reader.downloads.books.values
        let count = reader.downloads.allowed ? copies.filter(\.valid).count : 0
        NavigationLink(value: ReaderRoute.downloads) {
          LabeledContent("本机下载", value: "\(count) 本可用 · \(copies.filter { $0.needsCheck() }.count) 本待复核")
        }
        NavigationLink(value: ReaderRoute.conflicts) {
          LabeledContent("进度同步", value: "\(reader.progress.pending) 条待上传 · \(reader.progress.conflicts) 项冲突")
        }
        NavigationLink("服务器与账号", value: ReaderRoute.accounts)
        NavigationLink("播放与外观", value: ReaderRoute.preferences)
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("连接检查")
    .task(id: key) {
      results = [:]
      guard key.online, reader.active else { return }
      async let site: Void = run(.site, key)
      async let account: Void = run(.account, key)
      async let playback: Void = run(.playback, key)
      _ = await (site, account, playback)
    }
  }

  private func run(_ part: ConnectionCheck, _ key: Input) async {
    let value = await part.run(on: reader.site, api: reader.api, item: item, library: key.library)
    guard !Task.isCancelled, reader.active, key == input else { return }
    results[part] = value
  }

  private func check(_ part: ConnectionCheck, title: String) -> some View {
    HStack(spacing: 12) {
      if let result = results[part] {
        let icon =
          result.state == .ok
          ? "checkmark.circle.fill" : result.state == .notice ? "info.circle" : "exclamationmark.triangle.fill"
        Image(systemName: icon).font(.title3).foregroundStyle(result.state == .ok ? Color.forest : Color.rust)
          .accessibilityLabel(result.state == .ok ? "正常" : "需要留意")
      } else if input.online {
        ProgressView().controlSize(.small)
      } else {
        Image(systemName: "wifi.slash").foregroundStyle(Color.muted)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.body.weight(.medium))
        Text(results[part]?.detail ?? (input.online ? "正在检查…" : "等待联网")).font(.subheadline).foregroundStyle(Color.muted)
      }
    }.padding(.vertical, 5).accessibilityElement(children: .combine)
  }
}
