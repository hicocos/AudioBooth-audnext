import SwiftUI

struct SkipEditor: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let item: ReaderID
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
            Button("恢复完整播放") {
              intro = 0; outro = 0
            }
          } footer: {
            Text("只对这本书生效，设置会同步到其他设备。片头和片尾合计超过一集时长时，将完整播放该集。")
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
          Button("保存") { Task { await save() } }.disabled(original == nil || busy)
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
    do {
      let current = try await reader.api.skipSettings(item: item)
      original = current
      intro = current.introSeconds
      outro = current.outroSeconds
      problem = nil
    } catch { problem = ReaderError.message(error) }
  }

  private func save() async {
    guard let original, !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let value = try await reader.api.saveSkipSettings(original, intro: intro, outro: outro)
      if reader.player.book?.id == item { reader.player.skip = value }
      reader.downloads.cacheSkipSettings(value)
      dismiss()
    } catch {
      if (error as? ReaderError)?.code == "REVISION_MISMATCH" { await load() }
      problem = ReaderError.message(error)
    }
  }
}
