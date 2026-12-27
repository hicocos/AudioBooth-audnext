import SwiftUI

struct SpeedPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var preview: Double?
  @Environment(\.readerMotion) private var motion
  @Namespace private var selectedSpeed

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
              withAnimation(motion ? .snappy(duration: 0.22) : nil) { set(value) }
            } label: {
              Text(value.formatted() + "×").font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Color.onForest : Color.ink)
                .background {
                  if selected {
                    RoundedRectangle(cornerRadius: 12).fill(Color.forest).matchedGeometryEffect(
                      id: "speed",
                      in: selectedSpeed
                    )
                  }
                }
                .background(Color.mist, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityAddTraits(selected ? .isSelected : [])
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
    let player = reader.player
    NavigationStack {
      ScrollViewReader { proxy in
        List {
          if !player.preceding.isEmpty {
            Section("之前 · \(player.preceding.count) 项") {
              ForEach(player.preceding) { entry in row(entry) }
            }
          }
          if let current = player.current {
            Section("当前 · \(player.sequenceOffset + 1) / \(player.sequenceOffset + 1 + player.queue.count)") {
              Label(current.selection?.track.title ?? current.title, systemImage: "waveform")
                .font(.headline).foregroundStyle(Color.forest).id(current.id)
            }
          }
          Section("接下来 · \(player.queue.count) 项") {
            if player.queue.isEmpty {
              Text("当前连播已到最后一项。").foregroundStyle(Color.muted)
            }
            ForEach(player.queue) { entry in row(entry) }
          }
        }
        .task {
          if !player.preceding.isEmpty, let current = player.current { proxy.scrollTo(current.id, anchor: .center) }
        }
      }
      .navigationTitle("当前连播")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func row(_ entry: PlayRequest) -> some View {
    Button {
      guard reader.active && reader.rules.webPlayback else { return }
      dismiss()
      reader.player.selectEntry(entry.id, startPlayback: true)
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
}

struct SourcePanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let player = reader.player
    NavigationStack {
      List {
        Section {
          if let book = player.book {
            Text(book.title).font(.headline)
            LabeledContent("当前来源", value: source)
          }
        }
        Section {
          ForEach(PlaybackPreference.allCases, id: \.self) { mode in
            Button {
              dismiss()
              player.changeSource(to: mode)
            } label: {
              HStack {
                Text(mode.label)
                Spacer()
                if player.offline == nil && player.sessionPreference == mode {
                  Image(systemName: "checkmark").accessibilityLabel("当前选择")
                }
              }
            }.disabled(!reader.online)
          }
          if let version = player.timeline?.mediaVersionId, reader.downloads.allowed,
            reader.downloads.books[version]?.valid == true
          {
            Button {
              dismiss()
              player.changeSource(to: nil)
            } label: {
              HStack {
                Text("本机下载")
                Spacer()
                if player.offline != nil { Image(systemName: "checkmark").accessibilityLabel("当前选择") }
              }
            }
          }
        } footer: {
          Text("本次播放从当前进度重新打开。自动选择会逐轨优先使用原音，遇到不支持的格式时尝试转码。默认播放偏好可在播放设置中修改。")
        }
      }
      .readerPage("切换播放来源")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }.presentationDetents([.medium, .large])
  }

  private var source: String {
    if reader.player.offline != nil { return "本机下载" }
    switch reader.player.mode {
    case .direct: return "原音直放"
    case .remux: return "重封装"
    case .transcode: return "转码播放"
    case nil: return reader.player.sessionPreference.label
    }
  }
}
