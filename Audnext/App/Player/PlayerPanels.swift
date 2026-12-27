import SwiftUI

struct SpeedPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var preview: Double?

  var body: some View {
    NavigationStack {
      VStack(spacing: 20) {
        Text((preview ?? reader.player.speed).formatted(.number.precision(.fractionLength(1...2))) + "×")
          .font(.system(size: 42, weight: .semibold, design: .rounded))
          .foregroundStyle(Color.forest)
          .monospacedDigit()
        Slider(value: Binding(get: { preview ?? reader.player.speed }, set: { preview = $0 }), in: 0.5...3, step: 0.05)
        { editing in
          if !editing, let preview { set(preview); self.preview = nil }
        }
        .accessibilityLabel("播放倍速")
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 66))], spacing: 10) {
          ForEach([0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3] as [Double], id: \.self) { value in
            let selected = abs(reader.player.speed - value) < 0.001
            Button {
              set(value)
            } label: {
              Text(value.formatted() + "×").font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Color.onForest : Color.ink)
                .background(selected ? Color.forest : Color.mist, in: RoundedRectangle(cornerRadius: 12))
            }
          }
        }
      }
      .padding(24)
      .navigationTitle("播放倍速")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func set(_ rate: Double) {
    let speed = (rate * 100).rounded() / 100
    reader.settings.speed = speed
    reader.player.setSpeed(speed)
  }
}

struct SleepPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var custom = 25

  var body: some View {
    NavigationStack {
      List {
        if let plan = reader.player.sleep {
          Section("当前定时") {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
              switch plan {
              case .until(let end):
                Label(
                  "剩余 \(ListeningTime.clock(Int64(end.timeIntervalSince(tick.date) * 1000)))",
                  systemImage: "moon.fill"
                )
                .monospacedDigit()
              case .episodes(let count):
                Label("再听 \(count) 集后暂停", systemImage: "moon.fill")
              case .chapter(let end):
                Label("听到 \(ListeningTime.clock(end)) 暂停", systemImage: "moon.fill").monospacedDigit()
              }
            }
            Button("取消定时", role: .destructive) {
              reader.player.cancelSleep(); dismiss()
            }
          }
        }
        Section {
          Toggle(
            "到时播完本章再停",
            isOn: Binding(
              get: { reader.settings.finishChapter },
              set: {
                reader.settings.finishChapter = $0; reader.player.finishChapter = $0
              }
            )
          )
        } footer: {
          Text("只影响按时间定时，切换时保留当前倒计时。")
        }
        if reader.player.timeline != nil {
          Section("按章节") {
            ForEach([1, 2, 3], id: \.self) { count in
              Button(count == 1 ? "本集结束时" : "听完 \(count) 集后") {
                reader.player.setSleep(chapters: count)
                dismiss()
              }
            }
          }
        }
        Section("按时间") {
          ForEach([10, 15, 30, 45, 60, 90], id: \.self) { minutes in
            Button("\(minutes) 分钟后") {
              reader.player.setSleep(minutes: minutes); dismiss()
            }
          }
          Stepper("自定义 · \(custom) 分钟", value: $custom, in: 1...180)
          Button("开始自定义定时") {
            reader.player.setSleep(minutes: custom); dismiss()
          }
        }
      }
      .navigationTitle("定时关闭")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

struct PlaybackQueueSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    @Bindable var player = reader.player
    NavigationStack {
      List {
        if let current = player.current {
          Section("当前") {
            Label(current.selection?.track.title ?? current.title, systemImage: "waveform")
              .font(.headline).foregroundStyle(Color.forest)
          }
        }
        Section {
          if player.queue.isEmpty {
            Text("长按书库里的书目即可加入待播。").foregroundStyle(Color.muted)
          }
          ForEach(player.queue) { entry in
            Button {
              guard let index = player.queue.firstIndex(where: { $0.id == entry.id }) else { return }
              dismiss()
              let following = Array(player.queue.dropFirst(index + 1))
              reader.play(entry, then: following)
            } label: {
              HStack {
                VStack(alignment: .leading, spacing: 5) {
                  Text(entry.selection?.track.title ?? entry.title).foregroundStyle(Color.ink)
                  if entry.selection != nil { Text(entry.title).font(.caption).foregroundStyle(Color.muted) }
                }
                Spacer()
                Image(systemName: "play.circle")
              }
            }
          }
          .onDelete { player.queue.remove(atOffsets: $0) }
          .onMove { source, destination in player.queue.move(fromOffsets: source, toOffset: destination) }
        } header: {
          HStack {
            Text("接下来 · \(player.queue.count) 项")
            Spacer()
            if !player.queue.isEmpty {
              Button("清空") { player.queue.removeAll() }
            }
          }
        }
      }
      .navigationTitle("播放队列")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(player.queue.isEmpty) }
      }
    }
    .presentationDetents([.medium, .large])
  }
}
