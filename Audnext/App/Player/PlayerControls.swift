import AVKit
import SwiftUI

struct PlayerBackdrop: View {
  @Environment(\.playerTint) private var tint
  @Environment(\.colorScheme) private var scheme
  @Environment(\.readerBlack) private var black
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.readerMotion) private var motion

  var body: some View {
    ReaderBackdrop()
      .overlay {
        if !reduceTransparency && !(black && scheme == .dark) {
          LinearGradient(
            colors: [tint.opacity(0.23), tint.opacity(0.075), .clear],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
          .animation(motion ? .easeInOut(duration: 0.35) : nil, value: tint)
        }
      }
      .ignoresSafeArea().allowsHitTesting(false)
  }
}

struct PlayerTransport: View {
  @Environment(ReaderContext.self) private var reader
  let compact: Bool

  var body: some View {
    let player = reader.player
    let jump = player.seekStep
    let seconds = jump / 1000
    let back = player.backStep / 1000
    let busy = player.wantsPlayback && (player.state == .loading || player.state == .buffering)
    HStack(spacing: 0) {
      transport("上一集", "backward.end.fill") { player.previous() }.disabled(!player.canPrevious)
      Spacer(minLength: 0)
      transport("后退 \(back) 秒", "gobackward.\(back)") { player.userSeek(player.positionMs - player.backStep) }
        .disabled(player.timeline == nil)
      Spacer(minLength: 0)
      Button {
        player.toggle()
      } label: {
        ZStack {
          Circle().fill(Color.forest)
          if busy {
            ProgressView().tint(Color.onForest).controlSize(.large)
            Image(systemName: "pause.fill").font(.caption2).foregroundStyle(Color.onForest)
          } else {
            Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill")
              .font(.system(size: compact ? 25 : 30, weight: .bold))
              .foregroundStyle(Color.onForest)
              .offset(x: player.wantsPlayback ? 0 : 2)
          }
        }
        .frame(width: compact ? 60 : 76, height: compact ? 60 : 76)
      }
      .accessibilityLabel(player.wantsPlayback ? "暂停" : "播放")
      Spacer(minLength: 0)
      transport("前进 \(seconds) 秒", "goforward.\(seconds)") { player.userSeek(player.positionMs + jump) }
        .disabled(player.timeline == nil)
      Spacer(minLength: 0)
      transport("下一集", "forward.end.fill") { player.next() }.disabled(!player.canNext)
    }
    .foregroundStyle(Color.ink)
    .overlay { TransportHighlight() }
  }

  private func transport(_ label: String, _ symbol: String, action: @escaping @MainActor () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 24, weight: .medium))
        .frame(width: 48, height: 48)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(label)
  }
}

struct PlayerScrubber: View {
  @Environment(\.readerGlass) private var glass
  let jump: @MainActor () -> Void
  @Environment(ReaderContext.self) private var reader
  @State private var scrubbing: Double?
  @State private var window: ClosedRange<Int64>?
  @State private var dragScope: SeekScope?

  private var span: ClosedRange<Int64> {
    let player = reader.player
    if let window { return window }
    guard !reader.settings.showBookTime, let chapter = player.chapter else { return player.range }
    let start = max(chapter.startMs, player.range.lowerBound)
    let end = min(chapter.endMs, player.range.upperBound)
    return start < end ? start...end : player.range
  }

  var body: some View {
    let player = reader.player
    let start = span.lowerBound
    let total = span.upperBound - start
    let elapsed = scrubbing.map { Int64($0 * Double(total)) } ?? (player.positionMs - start)
    let value = Binding<Double>(
      get: { scrubbing ?? ListeningTime.fraction(player.positionMs - start, of: total) },
      set: { scrubbing = $0 }
    )
    VStack(spacing: 0) {
      Slider(value: value, in: 0...1) { editing in
        if editing {
          dragScope = player.seekScope
          window = span
        } else {
          defer {
            scrubbing = nil
            window = nil
            dragScope = nil
          }
          guard let fraction = scrubbing, let dragScope, dragScope == player.seekScope else { return }
          let destination = min(span.upperBound - 1, span.lowerBound + Int64(fraction * Double(total)))
          player.userSeek(destination)
        }
      }
      .disabled(total <= 0)
      .background {
        if glass { GlassScale(fraction: value.wrappedValue, editing: scrubbing != nil) }
      }
      .onChange(of: player.seekScope) {
        dragScope = nil
        window = nil
        scrubbing = nil
      }
      .overlay(alignment: .bottom) {
        if scrubbing != nil, let layout = player.timeline, dragScope == player.seekScope {
          let target = min(span.upperBound - 1, start + elapsed)
          VStack(spacing: 3) {
            Text(layout.chapter(at: target)?.title ?? layout.track(at: target).title)
              .font(.subheadline.weight(.medium)).lineLimit(1)
            Text("全书 " + ListeningTime.clock(target))
              .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
          }
          .padding(.horizontal, 16).padding(.vertical, 9)
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
          .offset(y: -42).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .accessibilityLabel("播放进度")
      .accessibilityValue("\(ListeningTime.clock(elapsed))，共 \(ListeningTime.clock(total))")
      .accessibilityAdjustableAction { direction in
        player.userSeek(player.positionMs + (direction == .increment ? player.seekStep : -player.backStep))
      }
      HStack {
        Button(action: jump) {
          Text(ListeningTime.clock(elapsed)).frame(minHeight: 34)
        }
        .disabled(total <= 0)
        .accessibilityLabel("当前时间 \(ListeningTime.clock(elapsed))，跳转到指定时间")
        Spacer()
        if player.current?.selection != nil && player.hasSequence {
          Text("选集 \(player.sequenceOffset + 1) / \(player.selectionCount)")
            .lineLimit(1).minimumScaleFactor(0.75)
        } else if player.current?.selection == nil {
          Button {
            reader.settings.showBookTime.toggle()
          } label: {
            HStack(spacing: 5) {
              Text("全书 " + ListeningTime.percent(start + elapsed, of: player.durationMs))
              Image(systemName: "arrow.left.arrow.right").font(.caption2)
            }.frame(minHeight: 34)
          }
          .accessibilityLabel("切换整书与本集时间，全书进度 \(ListeningTime.percent(start+elapsed,of:player.durationMs))")
        }
        Spacer()
        Button {
          reader.settings.showRemaining.toggle()
        } label: {
          let left = reader.settings.showRemaining
          Text(left ? "−" + ListeningTime.clock(total - elapsed) : ListeningTime.clock(total))
            .lineLimit(1).minimumScaleFactor(0.76).frame(minHeight: 34)
        }
        .accessibilityLabel(reader.settings.showRemaining ? "剩余时间，切换总时长" : "总时长，切换剩余时间")
        .accessibilityValue(ListeningTime.clock(reader.settings.showRemaining ? total - elapsed : total))
      }
      .font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(Color.muted)
    }
    .onChange(of: player.current?.id) {
      scrubbing = nil; window = nil
    }
  }
}

struct FavoriteTrackButton: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion

  var body: some View {
    let state = reader.player.hearts
    let on = state.active == true
    SymbolButton(on ? "取消收藏本集" : "收藏本集", on ? "heart.fill" : "heart") {
      if let address = state.target { state.set(!on, for: address) }
    }
    .foregroundStyle(on ? Color.rust : Color.forest)
    .contentTransition(.symbolEffect(.replace))
    .animation(motion ? .snappy(duration: 0.2) : nil, value: on)
    .disabled(state.target == nil || state.writing)
    .overlay(alignment: .bottomTrailing) {
      if state.requested != nil || state.writing { ProgressView().controlSize(.mini) }
    }
  }
}

struct EmptyPlayer: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    VStack(spacing: 20) {
      Image("CloudMark").resizable().scaledToFit().frame(width: 106).accessibilityHidden(true)
      if let saved = reader.player.savedQueue, reader.rules.webPlayback,
        reader.online || reader.downloads.localMatch(saved.current) != nil
      {
        Text("上次在本机收听").font(.title2.bold()).foregroundStyle(Color.ink)
        VStack(spacing: 8) {
          Text(saved.current.title).font(.headline).multilineTextAlignment(.center).foregroundStyle(Color.ink)
          if let selection = saved.current.selection {
            Text(selection.track.title).font(.subheadline).foregroundStyle(Color.muted)
          }
          if !saved.following.isEmpty {
            Text("接下来还有 \(saved.following.count) 项").font(.subheadline).foregroundStyle(Color.muted)
          }
        }
        Button {
          reader.resumeList(saved)
        } label: {
          Label("继续收听", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        Button("清除本机连播记录") { reader.player.forgetQueue() }
      } else if !reader.online {
        Text("选择已下载的书目").font(.title2.bold()).foregroundStyle(Color.ink)
        if reader.offlineOnly {
          Button("打开本机下载") { reader.tab = .shelf }.buttonStyle(PrimaryButtonStyle())
        } else {
          NavigationLink("打开本机下载", value: ReaderRoute.downloads).buttonStyle(PrimaryButtonStyle())
        }
        NavigationLink("离线书单", value: ReaderRoute.lists)
      } else if let first = reader.library.listening.items.first, reader.rules.webPlayback,
        first.preview?.playable != false
      {
        Text("接着上次听").font(.title2.bold()).foregroundStyle(Color.ink)
        Text(first.title).font(.headline).multilineTextAlignment(.center).foregroundStyle(Color.muted)
        Button {
          reader.play(PlayRequest(first.id, title: first.title))
        } label: {
          Label("继续收听", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
      } else {
        Text("挑一本书，开始收听").font(.title2.bold()).foregroundStyle(Color.ink)
        Button("浏览书库") { reader.tab = .discover }.buttonStyle(PrimaryButtonStyle())
      }
      if !reader.offlineOnly { Button("打开书架") { reader.tab = .shelf } }
    }
    .padding(.horizontal, 40)
    .frame(maxWidth: 470, maxHeight: .infinity)
  }
}

/// Route selection stays in the system UI. Credentials and media URLs
/// remain exclusively with the local player.
struct AudioRouteButton: UIViewRepresentable {
  @Environment(\.playerTint) private var tint

  func makeUIView(context: Context) -> AVRoutePickerView {
    let picker = AVRoutePickerView()
    picker.prioritizesVideoDevices = false
    picker.accessibilityLabel = "选择音频输出设备"
    return picker
  }

  func updateUIView(_ picker: AVRoutePickerView, context: Context) {
    picker.tintColor = UIColor(Color.ink)
    picker.activeTintColor = UIColor(tint)
  }
}

struct CoverGestures: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  let bookmark: @MainActor () -> Void
  @State private var feedback: String?
  @State private var interaction = 0

  var body: some View {
    let step = reader.player.seekStep
    let seconds = String(step / 1000)
    let back = reader.player.backStep
    surface
      .overlay { hint }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("播放封面")
      .accessibilityAddTraits(.isButton)
      .accessibilityHint("轻点两下可播放或暂停")
      .accessibilityAction { reader.player.toggle() }
      .accessibilityAction(named: Text("后退 " + String(back / 1000) + " 秒")) { jump(-back) }
      .accessibilityAction(named: Text("快进 " + seconds + " 秒")) { jump(step) }
      .accessibilityAction(named: Text("添加书签")) { bookmark() }
  }

  private var surface: some View {
    GeometryReader { geometry in
      Color.clear
        .contentShape(Rectangle())
        .gesture(
          SpatialTapGesture(count: 2).onEnded { tap in
            tapped(x: tap.location.x, width: geometry.size.width)
          }
        )
        .onLongPressGesture(minimumDuration: 0.55) { bookmark() }
    }
  }

  @ViewBuilder private var hint: some View {
    if let message = feedback {
      Text(message).foregroundStyle(.white).font(.subheadline.weight(.semibold))
        .padding(.horizontal, 17).padding(.vertical, 11).background(.black.opacity(0.64), in: Capsule())
        .transition(.opacity).allowsHitTesting(false)
        .task(id: interaction) {
          do { try await Task.sleep(for: .milliseconds(720)) } catch { return }
          withAnimation(motion ? .easeOut(duration: 0.18) : nil) { feedback = nil }
        }
    }
  }

  private func tapped(x: CGFloat, width: CGFloat) {
    let player = reader.player
    if x < width * 0.42 {
      jump(-player.backStep)
    } else if x > width * 0.58 {
      jump(player.seekStep)
    } else {
      player.toggle()
      show(player.wantsPlayback ? "播放" : "已暂停")
    }
  }

  private func jump(_ step: Int64) {
    let player = reader.player
    let previous = player.positionMs
    let target = min(player.range.upperBound - 1, max(player.range.lowerBound, previous + step))
    guard (player.range.lowerBound..<player.range.upperBound).contains(target) else { return }
    if target == previous {
      show(step < 0 ? "已到开头" : "已到末尾")
    } else {
      player.userSeek(target)
      let amount = max(1, (abs(target - previous) + 500) / 1_000)
      show((step < 0 ? "后退 " : "快进 ") + "\(amount) 秒")
    }
  }

  private func show(_ text: String) {
    feedback = text
    interaction &+= 1
  }
}

struct PreparationProgress: View {
  let card: AlbumPreview

  var body: some View {
    VStack(spacing: 0) {
      ProgressView(value: ListeningTime.fraction(card.positionMs ?? 0, of: card.durationMs))
        .frame(height: 31).accessibilityHidden(true)
      HStack {
        if let point = card.positionMs {
          Text(ListeningTime.clock(point))
        } else {
          Text("等待收听位置")
        }
        Spacer()
        if let point = card.positionMs, let total = card.durationMs {
          Text("全书 " + ListeningTime.percent(point, of: total))
          Spacer()
        }
        if let total = card.durationMs { Text(ListeningTime.clock(total)) }
      }
      .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
      .lineLimit(1).minimumScaleFactor(0.75).frame(minHeight: 34)
    }
    .accessibilityElement(children: .combine)
    .accessibilityHint("音频准备好后可拖动进度")
  }
}

/// Let the existing buttons and their accessibility actions own every tap.
private struct TransportHighlight: View {
  @Environment(\.glassTouch) private var contact
  @Environment(\.playerTint) private var tint

  var body: some View {
    GeometryReader { proxy in
      if let contact, contact.down {
        let frame = proxy.frame(in: .global)
        let point = contact.point
        if frame.contains(point) {
          let center = UnitPoint(
            x: (point.x - frame.minX) / max(1, frame.width),
            y: (point.y - frame.minY) / max(1, frame.height)
          )
          RadialGradient(
            colors: [.white.opacity(0.32), tint.opacity(0.13), .clear],
            center: center,
            startRadius: 0,
            endRadius: 62
          )
          .clipShape(Capsule())
        }
      }
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}
