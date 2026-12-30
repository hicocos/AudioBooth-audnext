import SwiftUI

struct PreferencesScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var speedPanel = false
  @State private var effects = false
  @State private var clearingCaptions = false
  @State private var confirmMix = false

  @State private var editingShortcuts = false
  @State private var section: Panel
  @Environment(\.readerMotion) private var motion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.accessibilityReduceMotion) private var reduced

  enum Panel: String, CaseIterable {
    case appearance = "外观"
    case player = "播放"
    case tools = "工具"
    case network = "网络"
  }

  init(start: Panel = .appearance) { _section = State(initialValue: start) }

  var body: some View {
    VStack(spacing: 0) {
      Picker("设置栏目", selection: $section) {
        ForEach(Panel.allCases, id: \.self) { label in Text(label.rawValue).tag(label) }
      }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.vertical, 10)
      TabView(selection: $section) {
        appearance.tag(Panel.appearance)
        playback.tag(Panel.player)
        tools.tag(Panel.tools)
        network.tag(Panel.network)
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .animation(motion ? .easeOut(duration: 0.2) : nil, value: section)
      .scrollContentBackground(.hidden)
    }
    .sheet(isPresented: $editingShortcuts) { ShortcutEditor() }
    .readerPage("播放与外观")
    .confirmationDialog("允许与其他应用同时播放？", isPresented: $confirmMix, titleVisibility: .visible) {
      Button("开启混音") { reader.settings.mixAudio = true }
    } message: {
      Text("其他应用开始播放时可能同时听到两种声音。来电仍可能中断播放，耳机断开会暂停。混音时部分系统媒体控件可能不可用。")
    }
    .confirmationDialog("清除此账号在本机保存的全部字幕副本？", isPresented: $clearingCaptions, titleVisibility: .visible) {
      Button("清除字幕", role: .destructive) {
        Task {
          do { try await reader.captions.removeAll(); reader.message = "本机字幕副本已清除，原文件保留。" } catch {
            reader.message = ReaderError.message(error)
          }
        }
      }
    }
    .sheet(isPresented: $effects) { EffectsPanel() }
    .sheet(isPresented: $speedPanel) { SpeedPanel(editingDefault: true) }
  }

  private var appearance: some View {
    @Bindable var settings = reader.settings
    return Form {
      Section("外观") {
        Picker("主题", selection: $settings.theme) {
          Text("跟随系统").tag("system")
          Text("浅色").tag("light")
          Text("深色").tag("dark")
        }
        ThemeSwatches(selected: $settings.accent)
        Toggle("深色模式使用纯黑背景", isOn: $settings.trueBlack)
        Picker("界面材质", selection: $settings.glass) {
          Text("经典").tag(false)
          Text("玻璃").tag(true)
        }
        Toggle("播放器跟随封面取色", isOn: $settings.followCover)
        Toggle("夜间播放器", isOn: $settings.nightPlayer)
        if settings.nightPlayer {
          Text("夜间播放器使用黑底和暖色，暂时停用封面取色和声音光效。").font(.footnote).foregroundStyle(Color.muted)
        }
        Button("首页快捷入口") { editingShortcuts = true }
      }
      Section {
        if settings.glass && !reduceTransparency {
          Picker("玻璃背景", selection: $settings.glassPattern) {
            ForEach(GlassPattern.allCases) { pattern in Text(pattern.title).tag(pattern) }
          }.pickerStyle(.segmented)
          GlassPreview().listRowInsets(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14))
        }
        Toggle("减弱动效", isOn: $settings.reduceMotion)
        Toggle("播放时的声音光效", isOn: $settings.soundLight)
          .disabled(!settings.glass || settings.reduceMotion || reduced || reduceTransparency)
      } header: {
        Text("触摸与动效")
      } footer: {
        if reduceTransparency {
          Text("已按系统设置降低透明度，玻璃和触摸变形已暂停。")
        } else if reduced {
          Text("已按系统设置减弱动态效果。")
        } else if !settings.glass || settings.reduceMotion {
          Text("经典模式或减弱动效时，声音光效和触摸变形会暂停。")
        } else {
          Text("拖动滑块预览刻度放大。声音光效跟随本机播放的音频，不使用麦克风。夜间播放器和不支持取样的音源会停用光效。")
        }
      }
      TextSizePreferences()
      Section("播放器显示") {
        Toggle("进度条显示整书时间", isOn: $settings.showBookTime)
        Toggle("显示剩余时间", isOn: $settings.showRemaining)
        Toggle("锁屏隐藏书名与封面", isOn: $settings.privateLockScreen)
          .onChange(of: settings.privateLockScreen) { _, enabled in reader.player.privateLockScreen = enabled }
      }
    }
  }

  private var playback: some View {
    @Bindable var settings = reader.settings
    return Form {
      Section("播放控制") {
        Button {
          speedPanel = true
        } label: {
          HStack {
            Text("默认播放倍速").foregroundStyle(Color.ink)
            Spacer()
            Text(settings.speed.formatted() + "×")
          }
        }
        Button {
          effects = true
        } label: {
          LabeledContent("音效", value: settings.preset.title + (settings.fastPace ? " · 快节奏" : ""))
        }
        Toggle(
          "与其他应用同时播放",
          isOn: Binding(
            get: { settings.mixAudio },
            set: { requested in
              if requested { confirmMix = true } else { settings.mixAudio = false }
            }
          )
        )
        .onChange(of: settings.mixAudio) { _, flag in reader.player.output.mixWithOthers(flag) }
        Picker("续播时回退", selection: $settings.rewindSeconds) {
          ForEach(ReaderSettings.rewindOptions, id: \.self) { value in
            Text(value == 0 ? "关闭" : "\(value) 秒").tag(value)
          }
        }
        if settings.rewindSeconds != 0 {
          Text("从进度续听或暂停至少 30 秒后生效。不会退到上一章，也不改变手动跳转的位置。")
            .font(.footnote).foregroundStyle(Color.muted)
        }
        Toggle("选集和书单自动连播", isOn: $settings.automaticNext)
        Toggle("整书播完后标记已听完", isOn: $settings.markCompleted)
          .onChange(of: settings.markCompleted) { _, enabled in
            if !enabled {
              if let item = reader.player.current?.itemId { reader.player.manualCompletion(item) }
              do { try reader.progress.cancelFinishes() } catch { reader.message = ReaderError.message(error) }
            } else if let item = reader.player.current?.itemId {
              reader.player.watchCompletion(item)
            }
          }
        Toggle("封面手势", isOn: $settings.coverGestures)
        if settings.coverGestures {
          Text("双击封面左侧后退，右侧快进，中间播放或暂停。长按添加书签。")
            .font(.footnote).foregroundStyle(Color.muted)
          Toggle("长按封面直接保存书签", isOn: $settings.quickBookmark)
        }
        Toggle("允许系统播放器添加书签", isOn: $settings.systemBookmarks)
          .onChange(of: settings.systemBookmarks) { reader.player.publish() }
        if settings.systemBookmarks {
          Text(settings.privateLockScreen ? "锁屏隐私已开启，系统书签已停用。" : "支持此操作的设备可直接保存当前位置。按钮是否显示由系统决定。")
            .font(.footnote).foregroundStyle(Color.muted)
        }
        Toggle("点开播放器时续播", isOn: $settings.resumeOnOpen)
        Toggle("跳转后显示撤销按钮", isOn: $settings.showSeekUndo)
      }
      Section {
        Picker("快进", selection: $settings.step) {
          ForEach([5, 10, 15, 30, 60], id: \.self) { seconds in
            Text("\(seconds) 秒").tag(Int64(seconds * 1000))
          }
        }
        .onChange(of: settings.step) { _, step in reader.player.seekStep = step }
        Picker("后退", selection: $settings.backOverride) {
          Text("跟随快进").tag(Int64(0))
          ForEach([5, 10, 15, 30, 60], id: \.self) { seconds in
            Text("\(seconds) 秒").tag(Int64(seconds * 1000))
          }
        }
        .onChange(of: settings.backOverride) { reader.player.publish() }
        Picker("耳机切换键", selection: $settings.remoteSkips) {
          Text("上一集与下一集").tag(false)
          Text("后退与快进").tag(true)
        }
        .onChange(of: settings.remoteSkips) { reader.player.publish() }
      } header: {
        Text("快进与后退")
      } footer: {
        Text("切换键设置也适用于系统播放器的上一首和下一首。应用内的上一集和下一集不受影响。")
      }
      Section {
        Picker("音频格式", selection: $settings.preference) {
          ForEach(PlaybackPreference.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
        }
        .onChange(of: settings.preference) { _, value in reader.player.preference = value }
      } footer: {
        Text("下次起播生效。自动选择会优先播放原音，必要时由站点重封装或转码。仅直放要求整本书的音轨都与设备兼容。")
      }
    }
  }

  private var tools: some View {
    @Bindable var settings = reader.settings
    return Form {
      Section {
        Toggle("定时到点播完本章再停", isOn: $settings.finishChapter)
          .onChange(of: settings.finishChapter) { _, flag in reader.player.finishChapter = flag }
        SleepPreferences()
      } header: {
        Text("睡眠定时")
      } footer: {
        Text("淡出只影响 Audnext 的音量。睡前位置可在定时面板或收听足迹回听，关闭后清除。")
      }
      Section {
        CaptionPreferences()
      } header: {
        Text("字幕跟读")
      } footer: {
        Text("仅在前台显示字幕并播放时保持亮屏，暂停或离开字幕页会恢复系统设置。")
      }
      Section {
        Toggle("记住最近搜索", isOn: $settings.rememberSearches)
      } footer: {
        Text("按账号和书库保存本机搜索与站点搜索，各保留最近 12 条。关闭后清除此账号在这台设备上的搜索记录。")
      }
      Section("本机记录") {
        NavigationLink("收听足迹与每日目标", value: ReaderRoute.localHistory)
        NavigationLink("我的书签", value: ReaderRoute.marks)
      }
    }
  }

  private var network: some View {
    @Bindable var settings = reader.settings
    return Form {
      Section("当前网络") {
        NavigationLink(value: ReaderRoute.diagnostics(reader.player.current?.itemId)) {
          LabeledContent("连接检查", value: reader.network.connectionDescription)
        }
        NavigationLink("管理本机下载", value: ReaderRoute.downloads)
      }
      Section {
        Toggle("仅在 Wi-Fi 下下载", isOn: $settings.wifiOnly)
          .onChange(of: settings.wifiOnly) { _, enabled in reader.downloads.networkPolicy(wifiOnly: enabled) }
        Toggle("优先播放本机副本", isOn: $settings.preferDownloaded)
          .onChange(of: settings.preferDownloaded) { _, enabled in reader.player.preferDownloaded = enabled }
        Toggle("断网时切换到本机", isOn: $settings.switchOnDisconnect)
          .onChange(of: settings.switchOnDisconnect) { _, enabled in reader.player.switchOnDisconnect = enabled }
      } header: {
        Text("本机下载")
      } footer: {
        Text("只使用同一音频版本且许可有效的副本。联网时会向站点确认下载权限。")
      }
      Section {
        Button("清除本机字幕副本", role: .destructive) { clearingCaptions = true }
        Button("清除封面、首页和详情缓存") {
          Task {
            await reader.covers.clearAll()
            reader.library.clearedPreviews()
            reader.message = "已清除封面、首页和详情缓存，本机下载会保留。"
          }
        }
      } footer: {
        Text("播放偏好只保存在本机，按站点和账号分别记录。片头片尾请在专辑详情中设置。")
      }
    }
  }
}

private struct TextSizePreferences: View {
  @Environment(ReaderContext.self) private var reader
  @State private var preview: Double?
  @State private var busy = false
  @State private var options = false
  @State private var problem: String?
  private var settings: ReaderSettings { reader.settings }

  var body: some View {
    Section {
      VStack(spacing: 10) {
        HStack {
          Text("界面字号")
          Spacer()
          Text("\(Int(preview ?? Double(settings.textPercent)))%").monospacedDigit()
          Button("还原") {
            settings.textPercent = 100; preview = nil
          }
          .buttonStyle(.borderless).disabled(settings.textPercent == 100 && preview == nil)
        }
        Slider(
          value: Binding(get: { preview ?? Double(settings.textPercent) }, set: { preview = $0 }),
          in: 80...150,
          step: 5
        ) { editing in
          if !editing, let preview {
            settings.textPercent = Int(preview.rounded())
            self.preview = nil
          }
        }
        .accessibilityLabel("界面字号")
        .accessibilityValue("\(settings.textPercent)%")
        .accessibilityAdjustableAction { direction in
          settings.textPercent = min(150, max(80, settings.textPercent + (direction == .increment ? 5 : -5)))
        }
      }
      Button {
        options = true
      } label: {
        if busy { ProgressView("正在同步外观") } else { Label("与账号同步外观", systemImage: "icloud") }
      }.disabled(busy || !reader.online)
      if let problem { StatusLine(problem) }
    } footer: {
      Text("100% 跟随 iPhone，调整时取最接近的系统字号。只在你选择时同步主题和字号，其他外观和播放偏好保留在本机。")
    }
    .confirmationDialog("同步主题和字号", isPresented: $options, titleVisibility: .visible) {
      Button("从账号读取") { Task { await sync(saving: false) } }
      Button("将本机外观保存到账号") { Task { await sync(saving: true) } }
    } message: {
      Text("读取会替换本机的主题和字号。保存会更新同一账号在站点的外观设置。")
    }
  }

  private func sync(saving: Bool) async {
    guard reader.active, reader.online, !busy else { return }
    let previous = settings.appearance
    busy = true
    problem = nil
    defer { busy = false }
    do {
      if saving {
        try await reader.api.saveAppearance(previous)
        guard reader.active else { return }
        reader.library.account?.preferences = previous
        reader.message = "已将主题和字号保存到账号。"
      } else {
        let latest = try await reader.api.readAppearance()
        guard reader.active else { return }
        try settings.apply(latest, replacing: previous)
        reader.library.account?.preferences = latest
        reader.message = "已应用账号的主题和字号。"
      }
    } catch { problem = ReaderError.message(error) }
  }
}
