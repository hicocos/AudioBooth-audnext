import SwiftUI

struct DevicesScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<ReaderDevice>()
  @State private var revoked = false
  @State private var selected: ReaderDevice?
  @State private var busy = false
  @State private var problem: String?

  var body: some View {
    List {
      Section {
        Picker("设备状态", selection: $revoked) {
          Text("已登记").tag(false)
          Text("已撤销").tag(true)
        }
        .pickerStyle(.segmented)
        if !revoked, store.loaded, store.nextCursor == nil, let limit = reader.library.account?.limits.deviceLimit {
          LabeledContent("登录设备名额", value: "\(store.items.count) / \(limit)")
        }
        if let problem { StatusLine(problem) }
      } footer: {
        Text("设备登记与在线播放名额分别计算。退出登录会保留登记，方便下次继续使用。")
      }
      Section {
        ForEach(store.items) { device in
          let current = reader.api.identity.deviceId == device.id
          HStack(alignment: .center, spacing: 14) {
            Image(systemName: current ? "iphone" : "desktopcomputer")
              .font(.title2).frame(width: 32).foregroundStyle(Color.forest)
            VStack(alignment: .leading, spacing: 6) {
              Text(device.name).font(.headline)
              let date = device.revokedAt ?? device.createdAt
              let label = device.revokedAt == nil ? "登记" : "撤销"
              Text("\(label)于 \(date.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 0)
            if device.revokedAt == nil {
              Group {
                if current {
                  Text("本机").fontWeight(.semibold).foregroundStyle(Color.forest).accessibilityLabel("这台 iPhone")
                } else {
                  Button("撤销", role: .destructive) { selected = device }
                    .buttonStyle(.borderless)
                }
              }
              .font(.subheadline).fixedSize(horizontal: true, vertical: false)
              .frame(minWidth: 44, minHeight: 44)
            }
          }.padding(.vertical, 4)
        }
        PageFooter(store: store, empty: "没有相应的设备") { more in await load(more: more) }
      }
    }
    .disabled(busy)
    .scrollContentBackground(.hidden)
    .readerPage("设备管理")
    .task(id: revoked) { await load(reset: true) }
    .refreshable { await load() }
    .confirmationDialog(
      "撤销这台设备？",
      isPresented: Binding(
        get: { selected != nil },
        set: { if !$0 { selected = nil } }
      ),
      titleVisibility: .visible,
      presenting: selected
    ) { device in
      Button("撤销设备", role: .destructive) { Task { await revoke(device) } }
    } message: { device in
      Text("“\(device.name)”的登录和相关授权会失效。这台设备尚未上传的收听记录可能无法再同步。")
    }
  }

  private func load(reset: Bool = false, more: Bool = false) async {
    await store.load(more: more, reset: reset) { cursor in
      try await reader.api.devices(revoked: revoked, cursor: cursor)
    }
  }

  private func revoke(_ device: ReaderDevice) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await reader.api.revokeOtherDevice(device)
      problem = nil
      await load()
    } catch { problem = ReaderError.message(error) }
  }
}
