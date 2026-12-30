import SwiftUI

struct SkipEditor: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let item: ReaderID
  var downloaded: SkipSettings?
  @State private var original: SkipSettings?
  @State private var sample: SkipSample?
  @State private var intro = 0
  @State private var outro = 0
  @State private var problem: String?
  @State private var busy = false

  var body: some View {
    NavigationStack {
      Form {
        if let problem { StatusLine(problem) }
        if let sample {
          Section {
            Text(sample.chapter.title).font(.headline).lineLimit(2)
            HStack {
              Text("打开设置时的进度")
              Spacer()
              Text(ListeningTime.clock(sample.elapsed) + " / " + ListeningTime.clock(sample.chapter.durationMs))
                .monospacedDigit()
            }.font(.subheadline).foregroundStyle(Color.muted)
            if sample.playsInFull(intro: intro, outro: outro) {
              Label("片头和片尾合计已超过或等于本章时长，本章将完整播放。", systemImage: "info.circle")
                .font(.caption).foregroundStyle(Color.rust)
            }
          }
        }
        if original != nil {
          Section {
            setting("片头", seconds: $intro)
            if let value = sample?.introSeconds {
              Button("用当前进度设片头 · \(value) 秒") { intro = value }
            }
            setting("片尾", seconds: $outro)
            if let value = sample?.outroSeconds {
              Button("用剩余时间设片尾 · \(value) 秒") { outro = value }
            }
            Button("重置") {
              intro = 0; outro = 0
            }
          } footer: {
            Text("仅对当前专辑生效。离线修改会在联网后同步，其他设备已修改时保留站点上的新设置。过短的章节会完整播放。")
          }.disabled(busy)
        } else if problem == nil {
          ProgressView()
        }
      }
      .navigationTitle("跳过片头片尾")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { Task { await save() } }.disabled(
            original == nil || busy || reader.skips.sending.contains(item)
          )
        }
      }
      .task(id: item) { await load() }
    }
    .interactiveDismissDisabled(busy)
    .presentationDetents([.large, .medium])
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
    let active = reader.player.book?.id == item
    if active, let book = reader.player.book, reader.player.tracksPosition(in: book),
      let timeline = reader.player.timeline
    {
      sample = SkipSample(timeline: timeline, at: reader.player.displayedMs)
    }
    let fallback = active ? reader.player.skip ?? downloaded : downloaded
    let local = reader.skips.local(item, fallback: fallback)
    original = local
    intro = local.introSeconds
    outro = local.outroSeconds
    problem = nil
    let latest = await reader.skips.read(item, online: reader.online, fallback: fallback)
    guard !Task.isCancelled, !busy, original == local,
      intro == local.introSeconds, outro == local.outroSeconds
    else { return }
    original = latest
    intro = latest.introSeconds
    outro = latest.outroSeconds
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
