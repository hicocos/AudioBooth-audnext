import SwiftUI

struct PlayerBackdrop: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    ZStack {
      ReaderBackdrop()
      if !reduceTransparency, let book = reader.player.book {
        BookArtwork(cover: book.cover, title: book.title, size: 240, radius: 0)
          .blur(radius: 64)
          .opacity(0.16)
          .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
          .accessibilityHidden(true)
      }
    }
    .ignoresSafeArea()
  }
}

struct PlayerTransport: View {
  @Environment(ReaderContext.self) private var reader
  let compact: Bool

  var body: some View {
    let player = reader.player
    let jump = player.seekStep
    let seconds = jump / 1000
    let busy = player.wantsPlayback && (player.state == .loading || player.state == .buffering)
    HStack(spacing: 0) {
      transport("上一集", "backward.end.fill") { player.previous() }.disabled(player.timeline == nil)
      Spacer(minLength: 0)
      transport("后退 \(seconds) 秒", "gobackward.\(seconds)") { player.seek(player.positionMs - jump) }
        .disabled(player.timeline == nil)
      Spacer(minLength: 0)
      Button {
        if busy { player.stop() } else { player.toggle() }
      } label: {
        ZStack {
          Circle().fill(Color.forest)
          if busy {
            ProgressView().tint(Color.onForest).controlSize(.large)
            Image(systemName: "stop.fill").font(.caption2).foregroundStyle(Color.onForest)
          } else {
            Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill")
              .font(.system(size: compact ? 25 : 30, weight: .bold))
              .foregroundStyle(Color.onForest)
              .offset(x: player.wantsPlayback ? 0 : 2)
          }
        }
        .frame(width: compact ? 60 : 76, height: compact ? 60 : 76)
      }
      .accessibilityLabel(busy ? "取消播放" : player.wantsPlayback ? "暂停" : "播放")
      Spacer(minLength: 0)
      transport("前进 \(seconds) 秒", "goforward.\(seconds)") { player.seek(player.positionMs + jump) }
        .disabled(player.timeline == nil)
      Spacer(minLength: 0)
      transport("下一集", "forward.end.fill") { player.next() }.disabled(!player.canNext)
    }
    .foregroundStyle(Color.ink)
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
  let jump: @MainActor () -> Void
  @Environment(ReaderContext.self) private var reader
  @State private var scrubbing: Double?
  @State private var window: ClosedRange<Int64>?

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
          window = span
        } else if let fraction = scrubbing {
          let destination = min(span.upperBound - 1, span.lowerBound + Int64(fraction * Double(total)))
          scrubbing = nil
          window = nil
          player.seek(destination)
        } else {
          window = nil
        }
      }
      .disabled(total <= 0)
      .accessibilityLabel("播放进度")
      .accessibilityValue("\(ListeningTime.clock(elapsed))，共 \(ListeningTime.clock(total))")
      .accessibilityAdjustableAction { direction in
        player.seek(player.positionMs + (direction == .increment ? player.seekStep : -player.seekStep))
      }
      HStack {
        Button(action: jump) {
          Text(ListeningTime.clock(elapsed)).frame(minHeight: 34)
        }
        .disabled(total <= 0)
        .accessibilityLabel("当前时间 \(ListeningTime.clock(elapsed))，跳转到指定时间")
        Spacer()
        if player.current?.selection == nil {
          Button {
            reader.settings.showBookTime.toggle()
          } label: {
            HStack(spacing: 5) {
              Text(reader.settings.showBookTime ? "整书" : "本集")
              Image(systemName: "arrow.left.arrow.right").font(.caption2)
            }.frame(minHeight: 34)
          }
          .accessibilityLabel("切换整书与本集时间")
        }
        Spacer()
        Text("−" + ListeningTime.clock(total - elapsed))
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
  let book: BookDetail
  @State private var favorites = Set<ReaderID>()
  @State private var ready = false

  var body: some View {
    let trackId = reader.player.track?.id
    let on = trackId.map { favorites.contains($0) } ?? false
    SymbolButton(on ? "取消收藏本集" : "收藏本集", on ? "heart.fill" : "heart") {
      guard let trackId else { return }
      Task {
        do {
          try await reader.library.setTrackFavorite(!on, item: book.id, track: trackId)
          if on { favorites.remove(trackId) } else { favorites.insert(trackId) }
        } catch { reader.message = ReaderError.message(error) }
      }
    }
    .foregroundStyle(on ? Color.rust : Color.forest)
    .disabled(!ready || trackId == nil || reader.library.changing.contains(CollectionMember(book.id, track: trackId)))
    .task(id: "\(book.id)-\(reader.library.tracksChanged)") {
      ready = false
      do {
        let state = try await reader.api.favoriteTracks(item: book.id)
        guard !Task.isCancelled, state.mediaVersionId == book.mediaVersionId else { return }
        favorites = Set(state.trackIds)
        ready = true
      } catch {
        if !Task.isCancelled { reader.message = ReaderError.message(error) }
      }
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
            Text("待播 \(saved.following.count) 项").font(.subheadline).foregroundStyle(Color.muted)
          }
        }
        Button {
          reader.play(saved.current, then: saved.following)
        } label: {
          Label("继续收听", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        Button("清除本机待播记录") { reader.player.forgetQueue() }
      } else if reader.offlineOnly {
        Text("选择已下载的书目").font(.title2.bold()).foregroundStyle(Color.ink)
        Button("打开本机下载") { reader.tab = .shelf }.buttonStyle(PrimaryButtonStyle())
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
