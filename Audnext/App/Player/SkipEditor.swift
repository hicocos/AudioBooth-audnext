import SwiftUI

struct SkipEditor: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let item: ReaderID
  var downloaded: SkipSettings?
  @State private var original: SkipSettings?
  @State private var intro = 0
  @State private var outro = 0
  @State private var problem: String?
  @State private var busy = false

  var body: some View {
    NavigationStack {
      Form {
        if let problem { StatusLine(problem) { Task { await load() } } }
        if original != nil {
          Section {
            setting("片头", seconds: $intro)
            setting("片尾", seconds: $outro)
            Button("重置") {
              intro = 0; outro = 0
            }
          } footer: {
            Text("仅对当前专辑生效。离线修改会在联网后同步，其他设备已修改时保留站点上的新设置。过短的章节会完整播放。")
          }
        } else if problem == nil {
          ProgressView()
        }
      }
      .navigationTitle("跳过片头片尾")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { Task { await save() } }.disabled(
            original == nil || busy || reader.skips.sending.contains(item)
          )
        }
      }
      .task { await load() }
    }
    .presentationDetents([.medium, .large])
  }

  private func setting(_ title: String, seconds: Binding<Int>) -> some View {
    VStack {
      Stepper("\(title) · \(seconds.wrappedValue) 秒", value: seconds, in: 0...180)
      Slider(
        value: Binding(get: { Double(seconds.wrappedValue) }, set: { seconds.wrappedValue = Int($0) }),
        in: 0...180,
        step: 1
      )
      .accessibilityLabel(title)
    }
  }

  private func load() async {
    let fallback = reader.player.book?.id == item ? reader.player.skip ?? downloaded : downloaded
    let current = await reader.skips.read(item, online: reader.online, fallback: fallback)
    original = current
    intro = current.introSeconds
    outro = current.outroSeconds
    problem = nil
  }

  private func save() async {
    guard let original, !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let outcome = try await reader.skips.save(original, intro: intro, outro: outro, online: reader.online)
      reader.message = outcome.message
      dismiss()
    } catch { problem = ReaderError.message(error) }
  }
}
