import SwiftUI

struct SpeedPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var preview: Double?
  @Environment(\.readerMotion) private var motion
  @Namespace private var selectedSpeed
  var editingDefault = false
  private var current: Double { editingDefault ? reader.settings.speed : reader.player.speed }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          HStack(spacing: 20) {
            SymbolButton("减速 0.05 倍", "minus") { step(-1) }
              .background(Color.foam, in: Circle()).disabled(current <= 0.5 || preview != nil)
            Text((preview ?? current).formatted(.number.precision(.fractionLength(1...2))) + "×")
              .font(.system(size: 42, weight: .semibold, design: .rounded))
              .foregroundStyle(Color.forest)
              .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
              .frame(minWidth: 120)
            SymbolButton("加速 0.05 倍", "plus") { step(1) }
              .background(Color.foam, in: Circle()).disabled(current >= 3 || preview != nil)
          }
          Slider(value: Binding(get: { preview ?? current }, set: { preview = $0 }), in: 0.5...3, step: 0.05) {
            editing in
            if !editing, let preview { set(preview); self.preview = nil }
          }
          .accessibilityLabel("播放倍速")
          .accessibilityValue(current.formatted() + " 倍")
          .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
          }
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 66))], spacing: 10) {
            ForEach([0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3] as [Double], id: \.self) { value in
              let selected = abs(current - value) < 0.001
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
          if !editingDefault, let entry = reader.player.current {
            VStack(alignment: .leading, spacing: 6) {
              Toggle(
                "这本书单独记住倍速",
                isOn: Binding(
                  get: { reader.settings.customSpeed(for: entry.itemId) != nil },
                  set: { reader.player.useAlbumSpeed($0) }
                )
              )
              Text("《" + entry.title + "》 · 默认倍速 " + reader.settings.speed.formatted() + "×")
                .lineLimit(2).font(.caption).foregroundStyle(Color.muted)
            }.readerCard(inset: 14)
          }
        }.padding(22)
      }
      .scrollBounceBehavior(.basedOnSize)
      .navigationTitle(editingDefault ? "默认播放倍速" : "播放倍速")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
    .presentationDetents([.height(430), .large])
  }

  private func step(_ delta: Double) {
    set(min(3, max(0.5, ((current * 20).rounded() + delta) / 20)))
  }

  private func set(_ rate: Double) {
    let speed = (rate * 100).rounded() / 100
    reader.player.setSpeed(speed, defaultOnly: editingDefault)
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
