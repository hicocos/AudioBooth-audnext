import SwiftUI

struct TimeJumpSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var currentChapter: Bool
  @State private var text = ""
  @FocusState private var focused: Bool
  let timeline: Timeline
  let bounds: ClosedRange<Int64>
  let captured: Position

  init(timeline: Timeline, bounds: ClosedRange<Int64>, captured: Position, byChapter: Bool) {
    self.timeline = timeline
    self.bounds = bounds
    self.captured = captured
    _currentChapter = State(initialValue: byChapter)
  }

  private var chapterBounds: ClosedRange<Int64>? {
    guard let chapter = timeline.chapter(at: captured.bookMs) else { return nil }
    let start = max(chapter.startMs, bounds.lowerBound)
    let end = min(chapter.endMs, bounds.upperBound)
    return start < end ? start...end : nil
  }

  private var range: ClosedRange<Int64> { currentChapter ? chapterBounds ?? bounds : bounds }
  private var point: Int64? { ListeningTime.destination(text, within: range) }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if let chapterBounds, chapterBounds != bounds {
            Picker("计时起点", selection: $currentChapter) {
              Text(bounds.upperBound - bounds.lowerBound == timeline.durationMs ? "整书" : "所选音轨").tag(false)
              Text("本集").tag(true)
            }.pickerStyle(.segmented)
          }
          LabeledContent("当前位置", value: stamp(max(0, captured.bookMs - range.lowerBound)))
          TextField("输入时间，如 12:05 或 725", text: $text)
            .font(.title3.monospacedDigit())
            .keyboardType(.numbersAndPunctuation)
            .focused($focused)
            .submitLabel(.go)
            .onSubmit { jump() }
        } footer: {
          Text("支持秒数、分:秒、时:分:秒，可带小数。最远可跳至 \(stamp(range.upperBound - range.lowerBound - 1))。")
        }

        if let point {
          Section("目标位置") {
            if let chapter = timeline.chapter(at: point) { Text(chapter.title).font(.headline) }
            LabeledContent("整书时间", value: stamp(point))
          }
        } else if !text.isEmpty {
          Text("请检查时间格式和可跳转范围。").font(.footnote).foregroundStyle(Color.rust)
        }
      }
      .navigationTitle("跳转到指定时间")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("跳转") { jump() }.disabled(point == nil) }
      }
      .onAppear { focused = true }
    }
    .presentationDetents([.medium, .large])
  }

  private func stamp(_ value: Int64) -> String {
    let remainder = value % 1000
    return ListeningTime.clock(value) + (remainder == 0 ? "" : String(format: ".%03lld", remainder))
  }

  private func jump() {
    guard let point, reader.player.timeline?.mediaVersionId == timeline.mediaVersionId,
      reader.player.range == bounds
    else { return }
    reader.player.userSeek(point)
    dismiss()
  }
}
