import SwiftUI

struct SleepLabel: View {
  @Environment(ReaderContext.self) private var reader
  let plan: SleepPlan

  var body: some View {
    Group {
      switch plan {
      case .until:
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          let seconds = (reader.player.remainingSeconds() ?? 0).rounded(.up)
          Label("剩余 " + ListeningTime.clock(Int64(seconds) * 1_000), systemImage: "moon.fill")
        }
      case .episodes(let count):
        Label(count == 1 ? "本集结束时暂停" : "再听 \(count) 集", systemImage: "moon.fill")
      case .chapter(let end):
        if let index = reader.player.timeline?.chapterIndex(at: end - 1) {
          Label("第 \(index + 1) 章末暂停", systemImage: "moon.fill")
        } else {
          Label("听到 " + ListeningTime.clock(end), systemImage: "moon.fill")
        }
      }
    }.monospacedDigit()
  }
}

struct SleepPreferences: View {
  @Environment(ReaderContext.self) private var reader
  var body: some View {
    @Bindable var settings = reader.settings
    Picker("结束前淡出", selection: $settings.fadeSeconds) {
      ForEach(ReaderSettings.fadeOptions, id: \.self) { seconds in
        Text(seconds == 0 ? "关闭" : "\(seconds) 秒").tag(seconds)
      }
    }.onChange(of: settings.fadeSeconds) { reader.player.updateSleepGain() }
    Toggle("记住睡前位置", isOn: $settings.rememberBedtime)
      .onChange(of: settings.rememberBedtime) { _, enabled in
        if !enabled { reader.player.clearBedtime() }
      }
  }
}

struct SleepPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var type
  @State private var custom = ""
  @State private var editing = false
  @State private var byTime = true
  private var player: ReaderPlayer { reader.player }
  private var chapterLimit: Int { player.sleepChapterLimit }
  private let presets = [10, 15, 20, 30, 45, 60, 90, 120]
  private var valid: Int? {
    ListeningTime.timerCount(custom, maximum: byTime ? 360 : chapterLimit)
  }

  var body: some View {
    @Bindable var settings = reader.settings
    NavigationStack {
      List {
        if let plan = player.sleep {
          Section { current(plan) }.listRowBackground(Color.foam)
        } else if reader.settings.rememberBedtime, let record = player.bedtime {
          Section { BedtimeHistory(record: record, close: { dismiss() }) }
        }

        Section("按时间") {
          options(presets) { value in
            Button("\(value) 分钟") { set(minutes: value) }
          }
          HStack {
            Button("自定义时长") {
              byTime = true
              custom = String(settings.lastTimerMinutes)
              editing = true
            }
            Spacer()
            if !presets.contains(settings.lastTimerMinutes) {
              Button("上次 \(settings.lastTimerMinutes) 分钟") { set(minutes: settings.lastTimerMinutes) }
            } else {
              Text("1 – 360 分钟").font(.subheadline).foregroundStyle(Color.muted)
            }
          }.buttonStyle(.borderless)
          Toggle("到时播完本章再停", isOn: $settings.finishChapter)
            .onChange(of: settings.finishChapter) { _, enabled in player.finishChapter = enabled }
        }
        if chapterLimit > 0 {
          Section {
            options([1, 2, 3, 5].filter { $0 <= chapterLimit }) { count in
              Button(count == 1 ? "本集" : "\(count) 集") {
                player.setSleep(chapters: count); dismiss()
              }
            }
            if chapterLimit > 1 {
              Button {
                byTime = false
                custom = String(min(3, chapterLimit))
                editing = true
              } label: {
                LabeledContent("自定义集数", value: "1 – \(chapterLimit) 集")
              }
            }
          } header: {
            Text(player.current?.selection == nil ? "按章节 · 包含当前章" : "按选集顺序 · 包含当前集")
          } footer: {
            if player.moreFavorites { Text("收藏连播可跨页定时。若剩余集数不足，将在最后一集结束时暂停。") }
            if player.loop != nil { Text("按集定时会结束片段复听。") }
          }
        }
        Section {
          SleepPreferences()
          Toggle("夜间播放器", isOn: $settings.nightPlayer)
        } footer: {
          Text("淡出只降低本应用的播放音量。睡前位置仅保存在这台设备上，关闭后清除。")
        }
      }
      .scrollContentBackground(.hidden)
      .readerPage("睡眠定时")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
      .alert(byTime ? "自定义时长" : "自定义集数", isPresented: $editing) {
        TextField(byTime ? "分钟" : "集数", text: $custom).keyboardType(.numberPad)
        Button("取消", role: .cancel) {}
        Button("开始") {
          guard let count = valid else { return }
          if byTime { set(minutes: count) } else { player.setSleep(chapters: count); dismiss() }
        }.disabled(valid == nil)
      } message: {
        Text(byTime ? "填写 1 至 360 分钟。" : "从当前集算起，最多可选 \(chapterLimit) 集。")
      }
    }
    .presentationDetents([.large])
  }

  private func set(minutes: Int) {
    player.setSleep(minutes: minutes)
    dismiss()
  }

  private func options<Content: View>(_ values: [Int], @ViewBuilder action: @escaping (Int) -> Content) -> some View {
    let columns = type.isAccessibilitySize ? 2 : min(values.count, 4)
    return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: max(1, columns)), spacing: 9) {
      ForEach(values, id: \.self) { value in
        action(value)
          .buttonStyle(SleepOptionStyle())
      }
    }.padding(.vertical, 6)
  }

  private func current(_ plan: SleepPlan) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        SleepLabel(plan: plan).font(.headline).foregroundStyle(Color.forest)
        Spacer(minLength: 4)
        Button("取消定时") { player.cancelSleep() }
          .buttonStyle(.borderless).font(.subheadline).frame(minHeight: 44)
      }
      if case .until = plan {
        options([5, 10, 15]) { value in
          Button("+\(value) 分钟") { player.extendSleep(minutes: value) }
        }
      } else if player.extendedChapterPlan != nil {
        Button("再听一集", systemImage: "plus.circle") { player.extendSleepByOne() }
          .buttonStyle(.borderless).frame(minHeight: 44)
      }
    }
  }
}

private struct SleepOptionStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.subheadline.weight(.medium)).lineLimit(2).minimumScaleFactor(0.8)
      .foregroundStyle(Color.forest).frame(maxWidth: .infinity, minHeight: 44)
      .background(Color.forest.opacity(configuration.isPressed ? 0.24 : 0.1), in: RoundedRectangle(cornerRadius: 12))
      .contentShape(Rectangle())
  }
}

struct BedtimeHistory: View {
  @Environment(ReaderContext.self) private var reader
  let record: BedtimeRecord
  var close: (() -> Void)?
  @State private var problem: String?

  var body: some View {
    DisclosureGroup {
      VStack(alignment: .leading, spacing: 10) {
        Text(record.start.createdAt.formatted(date: .abbreviated, time: .shortened) + " 设定")
          .font(.caption).foregroundStyle(Color.muted)
        if let end = record.stop {
          Label("停在 " + ListeningTime.clock(end), systemImage: "pause.circle")
            .font(.subheadline.monospacedDigit())
          if !record.earlier.isEmpty {
            Text("从停止前开始听").font(.caption).foregroundStyle(Color.muted)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68))]) {
              ForEach(record.earlier, id: \.bookMs) { point in
                Button("\((end - point.bookMs) / 60_000) 分钟") { play(point) }
                  .buttonStyle(SleepOptionStyle())
              }
            }
          }
        }
        if let problem { StatusLine(problem) }
        HStack {
          Button("从定时起点听", systemImage: "play.fill") { play(record.start.position) }
          Spacer()
          Button("清除记录", role: .destructive) { reader.player.clearBedtime() }
        }.font(.subheadline).buttonStyle(.borderless).frame(minHeight: 44)
      }.padding(.vertical, 6)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "moon.stars.fill").font(.title2).foregroundStyle(Color.forest)
        VStack(alignment: .leading, spacing: 5) {
          Text("睡前回听").font(.headline)
          Text(record.start.title + " · " + ListeningTime.clock(record.start.position.bookMs))
            .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted).lineLimit(2)
        }
      }.padding(.vertical, 6)
    }
  }

  private func play(_ point: Position) {
    let item = record.start.item
    guard reader.player.bedtime == record, reader.rules.webPlayback else {
      problem = "这条睡前记录当前不可用。"
      return
    }
    let entry = PlayRequest(
      item,
      title: record.start.title,
      position: point,
      download: reader.online ? nil : point.mediaVersionId
    )
    guard reader.online || reader.downloads.localMatch(entry) != nil else {
      problem = "请联网后回听，或下载同一版本的音频。"
      return
    }
    close?()
    let player = reader.player
    if let current = player.current, current.itemId == item, player.hasSession,
      player.timeline?.contains(point) == true, player.range.contains(point.bookMs),
      point.bookMs < player.range.upperBound
    {
      reader.play(current.resuming(point))
    } else {
      reader.play(entry)
    }
  }
}
