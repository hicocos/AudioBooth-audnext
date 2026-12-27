import SwiftUI

struct RepeatPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let scope: RepeatScope
  @State private var chapter: Chapter?
  @State private var whole: Bool
  @State private var a: Int64
  @State private var b: Int64
  @State private var count: Int
  @State private var problem: String?

  init(scope: RepeatScope, chapter: Chapter?, loop: ListeningLoop?) {
    self.scope = scope
    let clip = Self.intersection(chapter, bounds: scope.bounds)
    let initial = clip ?? scope.bounds
    let start = loop?.start ?? initial.lowerBound
    let end = loop?.end ?? initial.upperBound
    _chapter = State(initialValue: chapter)
    _whole = State(initialValue: clip == nil || start < initial.lowerBound || end > initial.upperBound)
    _a = State(initialValue: start)
    _b = State(initialValue: end)
    _count = State(initialValue: loop?.count ?? 3)
  }

  private static func intersection(_ chapter: Chapter?, bounds: ClosedRange<Int64>) -> ClosedRange<Int64>? {
    guard let chapter else { return nil }
    let start = max(bounds.lowerBound, chapter.startMs)
    let end = min(bounds.upperBound, chapter.endMs)
    return end - start >= ListeningLoop.minimum ? start...end : nil
  }

  private var chapterRange: ClosedRange<Int64>? { Self.intersection(chapter, bounds: scope.bounds) }
  private var span: ClosedRange<Int64> { whole ? scope.bounds : (chapterRange ?? scope.bounds) }
  private var player: ReaderPlayer { reader.player }
  private var willCancelSleep: Bool {
    switch player.sleep {
    case .episodes, .chapter: true;
    default: false
    }
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          if let loop = player.loop {
            HStack {
              Label("复听中 · \(loop.label)", systemImage: "repeat").foregroundStyle(Color.forest)
              Spacer()
              Button("结束复听") {
                player.loop = nil; dismiss()
              }.buttonStyle(.bordered)
            }.font(.subheadline.weight(.medium))
          }
          if let chapter { Text(chapter.title).font(.headline).lineLimit(2) }
          options
          VStack(spacing: 16) {
            endpoint("起点 A", point: a, starting: true)
            Divider()
            endpoint("终点 B", point: b, starting: false)
          }.readerCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("播放次数").font(.headline)
            Picker("播放次数", selection: $count) {
              ForEach(ListeningLoop.counts, id: \.self) { number in
                Text(number == 0 ? "循环" : "\(number) 遍").tag(number)
              }
            }.pickerStyle(.segmented)
          }
          Text(count == 0 ? "手动跳出片段或结束复听后，恢复顺序播放。" : "最后一遍结束后，将从终点 B 继续播放。")
            .font(.footnote).foregroundStyle(Color.muted)
          if willCancelSleep { StatusLine("开始复听将取消按章节设置的定时。") }
          if let problem { StatusLine(problem) }
        }.padding(20).frame(maxWidth: 550)
      }
      .safeAreaInset(edge: .bottom) {
        Button("开始复听 · \(ListeningTime.clock(b - a))", systemImage: "repeat") {
          do {
            try player.startLoop(from: a, to: b, count: count, for: scope)
            dismiss()
          } catch { problem = ReaderError.message(error) }
        }.buttonStyle(PrimaryButtonStyle()).disabled(player.repeatScope != scope)
          .padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
      }
      .readerPage("片段复听")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }
    .presentationDetents([.large])
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        if let chapterRange {
          Button("本章") {
            whole = false; a = chapterRange.lowerBound; b = chapterRange.upperBound
          }
        }
        Button("刚才 30 秒") {
          let end = min(scope.bounds.upperBound, player.positionMs)
          guard end >= scope.bounds.lowerBound + ListeningLoop.minimum else { return }
          b = end
          a = max(scope.bounds.lowerBound, b - 30_000)
          if !span.contains(a) || !span.contains(b) { whole = true }
        }.disabled(player.positionMs < scope.bounds.lowerBound + ListeningLoop.minimum)
        if scope.member.trackId == nil && chapterRange != scope.bounds {
          Button("全书范围") { whole = true }.disabled(whole)
        }
      }.buttonStyle(.bordered).font(.subheadline.weight(.medium))
      Text(scope.member.trackId == nil ? "使用全书时间选择至少 2 秒的片段。" : "使用全书时间，仅可复听所选音轨内至少 2 秒的片段。")
        .font(.footnote).foregroundStyle(Color.muted)
      HStack {
        Text(ListeningTime.clock(span.lowerBound))
        Spacer()
        Text(ListeningTime.clock(span.upperBound))
      }.font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
    }
  }

  private func endpoint(_ title: String, point: Int64, starting: Bool) -> some View {
    let low = starting ? span.lowerBound : a + ListeningLoop.minimum
    let high = starting ? b - ListeningLoop.minimum : span.upperBound
    let current = player.positionMs
    let value = Binding<Double>(
      get: { Double(point) },
      set: { new in
        let clamped = min(high, max(low, Int64(new.rounded())))
        if starting { a = clamped } else { b = clamped }
      }
    )
    return VStack(spacing: 5) {
      HStack(spacing: 4) {
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.caption).foregroundStyle(Color.muted)
          Text(ListeningTime.clock(point)).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        Spacer()
        SymbolButton(title + "减一秒", "minus.circle") { value.wrappedValue -= 1_000 }.disabled(point <= low)
        SymbolButton(title + "加一秒", "plus.circle") { value.wrappedValue += 1_000 }.disabled(point >= high)
        Button("当前位置") { value.wrappedValue = Double(current) }
          .font(.subheadline.weight(.medium)).disabled(current < low || current > high)
      }
      Slider(value: value, in: Double(span.lowerBound)...Double(span.upperBound))
        .accessibilityLabel(title)
        .accessibilityValue(ListeningTime.clock(point))
        .disabled(low >= high)
    }
  }
}
