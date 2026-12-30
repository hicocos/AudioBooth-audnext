import SwiftUI

struct PlayerScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.verticalSizeClass) private var vertical
  @Environment(\.dynamicTypeSize) private var type
  @State private var panel: Panel?
  @State private var captured: Position?
  @State private var bookmarkBook: BookDetail?
  @State private var repeatTarget: RepeatScope?
  @State private var capturedMember: CollectionMember?
  @State private var capturedTitle: String?
  @State private var feedback: FeedbackTopic?
  private enum Panel: String, Identifiable {
    case speed, sleep, effects, loop, captions, source, queue, bookmarks, chapters, skip, addTrack, history, feedback,
      share,
      jump
    var id: String { rawValue }
  }

  private var player: ReaderPlayer { reader.player }

  var body: some View {
    Group {
      if let current = player.current {
        GeometryReader { geometry in
          let landscape = vertical == .compact && !type.isAccessibilitySize && geometry.size.width > 560
          let width = geometry.size.width
          let height = geometry.size.height
          let compact = height < 645 || width < 370 || type.isAccessibilitySize
          ScrollView {
            VStack(spacing: compact ? 6 : 9) {
              if landscape {
                let artWidth = max(130, min((height - 65) / 1.05, width * 0.32))
                HStack(spacing: width < 660 ? 16 : 26) {
                  VStack(spacing: 4) {
                    topBar
                    artwork(current, width: artWidth)
                  }.frame(width: max(205, artWidth))
                  controls(current, compact: true)
                }
              } else {
                topBar
                let allowance: CGFloat = compact ? 379 : 444
                let maximum: CGFloat = type.isAccessibilitySize ? (height > 680 ? 165 : 128) : 325
                let size = min(maximum, width * 0.68, max(120, (height - allowance) / 1.05))
                Spacer(minLength: 5)
                artwork(current, width: size)
                Spacer(minLength: 9)
                controls(current, compact: compact)
              }
            }
            .padding(.horizontal, width < 370 ? 16 : 23)
            .padding(.bottom, landscape ? 6 : 15)
            .frame(maxWidth: 910, minHeight: height)
            .frame(maxWidth: .infinity)
          }
          .scrollBounceBehavior(.basedOnSize)
          .scrollIndicators(.hidden)
        }
        .background { PlayerBackdrop() }
      } else {
        GeometryReader { geometry in
          ScrollView {
            EmptyPlayer()
              .frame(maxWidth: .infinity, minHeight: geometry.size.height)
          }.scrollBounceBehavior(.basedOnSize)
        }
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .background { if player.current == nil { ReaderBackdrop() } }
    .sheet(item: $panel) { panel in
      switch panel {
      case .jump:
        if let timeline = player.timeline, let captured {
          TimeJumpSheet(
            timeline: timeline,
            bounds: player.range,
            captured: captured,
            byChapter: !reader.settings.showBookTime
          )
        }
      case .share:
        if let book = player.book { ShareBookSheet(book: book, at: player.displayedMs) }
      case .feedback: FeedbackComposer(topic: feedback)
      case .speed: SpeedPanel()
      case .effects: EffectsPanel()
      case .loop:
        if let repeatTarget { RepeatPanel(scope: repeatTarget, chapter: player.chapter, loop: player.loop) }
      case .source: SourcePanel()
      case .captions: CaptionScreen()
      case .sleep: SleepPanel()
      case .queue: PlaybackQueueSheet()
      case .chapters:
        if let book = player.book { ChapterSheet(book: book, position: 0, preferLocal: player.offline != nil) }
      case .bookmarks:
        if let bookmarkBook { BookmarkSheet(book: bookmarkBook, capture: captured) }
      case .history:
        if let book = player.book { ListeningHistorySheet(book: book) }
      case .skip:
        if let item = player.book?.id { SkipEditor(item: item) }
      case .addTrack:
        if let capturedMember {
          AddToCollection(members: [capturedMember], capturedTitle: capturedTitle)
        }
      }
    }
    .onChange(of: player.current?.id) {
      // The presented sheet owns the member captured on the button tap.
      if panel != .addTrack && panel != .captions && panel != .queue && panel != .bookmarks { panel = nil }
    }
  }

  private var topBar: some View {
    HStack {
      if let book = player.book, reader.online || player.offline != nil {
        NavigationLink(value: ReaderRoute.book(book.id, version: player.offline?.version, preview: AlbumPreview(book)))
        {
          Image(systemName: "book.closed").font(.title3).frame(width: 44, height: 44)
        }.accessibilityLabel("专辑详情")
      } else {
        Color.clear.frame(width: 44, height: 44)
      }
      Spacer()
      HStack(spacing: 6) {
        if player.wantsPlayback && (player.state == .loading || player.state == .buffering) {
          ProgressView().controlSize(.small).accessibilityHidden(true)
        } else if player.state == .playing && player.sleep == nil {
          SoundWave()
        }
        if let plan = player.sleep {
          Button {
            panel = .sleep
          } label: {
            SleepLabel(plan: plan).lineLimit(1).minimumScaleFactor(0.78)
              .padding(.horizontal, 12).frame(minHeight: 34)
              .foregroundStyle(Color.forest).background(Color.foam, in: Capsule())
          }
        } else {
          Text(status).lineLimit(1)
        }
      }
      .font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted)
      Spacer()
      if let pending = player.pendingPlayback {
        SymbolButton(player.preparation == nil ? "关闭未开始的播放" : "取消播放准备", "xmark") {
          reader.cancelPreparation(pending.id)
        }
        .background(Color.foam, in: Circle())
      } else if player.hasSequence {
        SymbolButton("当前连播", "list.number") { panel = .queue }
      } else if reader.online && !reader.site.origin.isLocalHTTP && player.book != nil {
        SymbolButton("分享当前进度", "square.and.arrow.up") { panel = .share }
      } else {
        Color.clear.frame(width: 44, height: 44)
      }
    }
  }

  private var more: some View {
    @Bindable var settings = reader.settings
    return Menu {
      Toggle("播放器跟随封面取色", systemImage: "paintpalette", isOn: $settings.followCover)
      Toggle("夜间播放器", systemImage: "moon", isOn: $settings.nightPlayer)
      Divider()
      if reader.online && player.book != nil {
        Button("本书收听明细", systemImage: "clock.arrow.circlepath") { panel = .history }
      }
      if player.current != nil && !player.hasSequence {
        Button("当前连播", systemImage: "list.number") { panel = .queue }
      }
      if let back = player.returnPoint {
        Button("撤销跳转 · " + ListeningTime.clock(back.point.bookMs), systemImage: "arrow.uturn.backward") {
          player.undoSeek(back)
        }
      }
      if let target = player.repeatScope {
        Button("片段复听", systemImage: "repeat") {
          repeatTarget = target; panel = .loop
        }
      }
      if player.seekScope != nil { Button("字幕跟读", systemImage: "captions.bubble") { panel = .captions } }
      if player.seekScope != nil && !player.opening {
        Button("切换播放来源", systemImage: "arrow.triangle.swap") { panel = .source }
      }
      if player.book != nil && !player.awaitingPosition {
        Button("跳过片头片尾", systemImage: "forward.end") { panel = .skip }
      }
      if reader.online, let book = player.book {
        Button("加入书单", systemImage: "music.note.list") {
          guard let current = player.book, current.id == book.id, current.mediaVersionId == book.mediaVersionId else {
            return
          }
          if reader.rules.collectionTracks == true {
            // The resume cursor may already point into the next file at a
            // chapter timer. Capture the track still visible to the reader.
            guard !player.awaitingPosition, let track = player.track else { return }
            capturedMember = CollectionMember(current.id, track: track.id)
            capturedTitle = current.title + " · " + track.title
          } else {
            capturedMember = CollectionMember(current.id)
            capturedTitle = current.title + " · 整本"
          }
          panel = .addTrack
        }.disabled(player.awaitingPosition && reader.rules.collectionTracks == true)
        let favorite = reader.library.favorites[book.id] ?? book.favorite
        Button(favorite ? "取消整书收藏" : "收藏整本书", systemImage: "books.vertical") {
          Task {
            do { try await reader.library.setFavorite(!favorite, item: book.id) } catch {
              reader.message = ReaderError.message(error)
            }
          }
        }
        Button("反馈播放问题", systemImage: "text.bubble") {
          feedback = player.awaitingPosition ? FeedbackTopic(book) : FeedbackTopic(book, at: player.displayedMs)
          panel = .feedback
        }
        if let version = book.mediaVersionId {
          if reader.downloads.books[version] != nil {
            NavigationLink(value: ReaderRoute.downloads) {
              Label("管理本机副本", systemImage: "arrow.down.circle")
            }
          } else if book.canPlay && book.permissions.download && reader.downloads.allowed {
            Button("下载整本", systemImage: "arrow.down.circle") {
              Task {
                do {
                  let result = try await reader.downloads.enqueue(book)
                  reader.message = result.message()
                } catch { reader.message = ReaderError.message(error) }
              }
            }.disabled(reader.downloads.busy.contains(version))
          }
        }
        if let mode = player.mode {
          Text(mode == .direct ? "原音直放" : mode == .remux ? "重封装" : "转码播放")
        }
      }
      NavigationLink(value: ReaderRoute.playbackPreferences) { Label("播放设置", systemImage: "slider.horizontal.3") }
      Divider()
      Button(player.offline == nil ? "停止并释放名额" : "停止播放", systemImage: "stop.fill", role: .destructive) {
        player.stop()
      }
    } label: {
      Image(systemName: "ellipsis").font(.title3.weight(.medium)).frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
    }
    .accessibilityLabel("更多播放操作")
  }

  private var status: String {
    switch player.state {
    case .idle: "播放"
    case .loading: "正在准备音频"
    case .buffering: player.waitingForConnection ? "等待网络连接" : "正在缓冲"
    case .playing: player.offline != nil ? "本机播放" : "正在播放"
    case .paused:
      if player.waitingForConnection && !reader.online {
        "已暂停 · 等待网络"
      } else {
        player.resumeChoice == nil ? "已暂停" : "选择续听位置"
      }
    case .failed: "播放未完成"
    }
  }

  private func artwork(_ current: PlayRequest, width: CGFloat) -> some View {
    BookArtwork(cover: player.displayedCover, title: player.displayedTitle, size: 480, radius: 23)
      .frame(width: width, height: width * 1.05)
      .shadow(color: Color.black.opacity(0.16), radius: 22, y: 14)
      .overlay { if player.state == .playing { SoundEdge(radius: 23) } }
      .overlay {
        if reader.settings.coverGestures, !player.awaitingPosition, let timeline = player.timeline {
          CoverGestures {
            if reader.settings.quickBookmark {
              reader.addQuickBookmark()
            } else {
              showBookmarks(at: timeline.position(at: player.displayedMs))
            }
          }.id(current.id)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if player.seekScope != nil {
          SymbolButton("字幕跟读", "captions.bubble.fill") { panel = .captions }
            .foregroundStyle(.white).background(.black.opacity(0.48), in: Circle()).padding(9)
        }
      }
  }

  private func controls(_ current: PlayRequest, compact: Bool) -> some View {
    VStack(spacing: compact ? 8 : 14) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          let title = player.preparingCard == nil ? player.chapter?.title : current.selection?.track.title
          Text(title ?? player.displayedTitle).font(.title2.bold()).foregroundStyle(Color.ink)
            .lineLimit(2).minimumScaleFactor(0.81)
          if let hint = player.preparingCard {
            let subtitle = [hint.authors, hint.narrators].filter { !$0.isEmpty }.joined(separator: " · ")
            let fallback = player.preparation == nil ? "收听位置未确认" : "正在读取收听位置"
            Text(title != nil ? hint.title : (subtitle.isEmpty ? fallback : subtitle))
              .lineLimit(1).font(.subheadline).foregroundStyle(Color.muted)
          } else if let book = player.book, reader.online || player.offline != nil {
            NavigationLink(
              value: ReaderRoute.book(book.id, version: player.offline?.version, preview: AlbumPreview(book))
            ) {
              HStack(spacing: 5) {
                Text(book.title).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2.weight(.medium))
              }
              .font(.subheadline).foregroundStyle(Color.muted)
            }
          } else if let book = player.book {
            Text(book.title).lineLimit(1).font(.subheadline).foregroundStyle(Color.muted)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if reader.online, reader.rules.trackFavorites == true, player.book != nil, !player.awaitingPosition {
          FavoriteTrackButton()
        }
      }
      if player.checkingFavorites {
        ProgressView("正在核对收藏音频").font(.subheadline).controlSize(.small)
      } else if let issue = player.favoriteIssue {
        if player.favoriteRetry != nil {
          StatusLine(issue) { player.retryFavorites() }
        } else {
          StatusLine(issue)
        }
      }
      if case .failed(let text) = player.state {
        StatusLine(text) { player.resume() }
        NavigationLink(value: ReaderRoute.diagnostics(current.itemId)) {
          Label("检查连接和播放权限", systemImage: "network")
        }.font(.subheadline.weight(.medium))
      }
      if let choice = player.resumeChoice {
        VStack(alignment: .leading, spacing: 12) {
          Text(
            player.resumeRequiresStream
              ? "站点续听的这一集还没下载。可以从本机选集继续，也可以在线播放站点的最新进度。"
              : "本机和站点的续听位置不同。选择本次从哪里继续。"
          )
          .font(.subheadline).foregroundStyle(Color.muted)
          resumeButton(player.resumeRequiresStream ? "本机选集" : "本机记录", at: choice.local) {
            player.chooseResume(choice, useLocal: true)
          }
          Divider()
          resumeButton(player.resumeRequiresStream ? "在线播放" : "站点记录", at: choice.remote) {
            player.chooseResume(choice, useLocal: false)
          }.disabled(!reader.online)
        }
        .readerCard(inset: 16)
      } else {
        if let card = player.preparingCard {
          PreparationProgress(card: card, failed: player.preparation == nil)
        } else {
          PlayerScrubber { showTimeJump() }
        }
        if let loop = player.loop {
          HStack(spacing: 6) {
            Button {
              if let target = player.repeatScope { repeatTarget = target; panel = .loop }
            } label: {
              Label(
                "\(ListeningTime.clock(loop.start)) – \(ListeningTime.clock(loop.end)) · \(loop.label)",
                systemImage: "repeat"
              )
              .font(.caption.weight(.medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            }
            SymbolButton("结束复听", "xmark.circle") { player.loop = nil }
          }.padding(.leading, 14).background(Color.foam, in: Capsule())
        }
        PlayerTransport(compact: compact)
      }
      HStack(spacing: 0) {
        tool("目录", icon: "list.bullet") { panel = .chapters }.playbackControlEnabled(
          player.book != nil && !player.awaitingPosition
        )
        Button {
          panel = .speed
        } label: {
          Group {
            if player.speed == 1 {
              Image(systemName: "speedometer").font(.system(size: 20, weight: .medium))
            } else {
              Text(player.speed.formatted(.number.precision(.fractionLength(0...2))) + "×")
                .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(Color.forest)
                .lineLimit(1).minimumScaleFactor(0.7)
            }
          }.frame(maxWidth: .infinity, minHeight: 49).contentShape(Rectangle())
        }.foregroundStyle(Color.ink).accessibilityLabel("倍速").accessibilityValue(player.speed.formatted() + " 倍")
        tool(player.sleep == nil ? "定时" : "计时中", icon: player.sleep == nil ? "moon" : "moon.fill") {
          panel = .sleep
        }
        tool("音效", icon: "slider.vertical.3") { panel = .effects }
          .accessibilityValue(reader.settings.preset.title)
        tool("书签", icon: "bookmark") {
          showBookmarks()
        }
        .playbackControlEnabled(player.book != nil && !player.awaitingPosition)
        more
      }
      if !player.awaitingPosition, let timeline = player.timeline {
        HStack(spacing: 10) {
          AudioRouteButton().frame(width: 44, height: 44)
          Spacer(minLength: 0)
          if reader.settings.showSeekUndo, let back = player.returnPoint {
            HStack(spacing: 0) {
              Button {
                player.undoSeek(back)
              } label: {
                Label("回到 " + ListeningTime.clock(back.point.bookMs), systemImage: "arrow.uturn.backward")
                  .font(.subheadline.weight(.semibold)).monospacedDigit()
                  .lineLimit(1).minimumScaleFactor(0.75)
                  .padding(.leading, 14).frame(minHeight: 44)
              }
              .accessibilityHint("撤销刚才的跳转")
              SymbolButton("关闭撤销提示", "xmark.circle") { player.clearReturnPoint() }
            }.background(Color.foam, in: Capsule())
          } else {
            Button {
              showBookmarks(at: timeline.position(at: player.displayedMs))
            } label: {
              Label("在 \(ListeningTime.clock(player.clockMs)) 添加书签", systemImage: "plus")
                .font(.caption.weight(.medium)).monospacedDigit()
                .padding(.vertical, 9).padding(.horizontal, 16)
                .background(Color.foam, in: Capsule())
            }
          }
          Spacer(minLength: 0)
          if reader.online && !reader.site.origin.isLocalHTTP && player.hasSequence {
            SymbolButton("分享当前进度", "square.and.arrow.up") { panel = .share }
          } else {
            SymbolButton("跳转到指定时间", "clock.arrow.circlepath") { showTimeJump() }
          }
        }
      }
    }
  }

  private func resumeButton(_ title: String, at point: Position, action: @escaping @MainActor () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: "play.circle.fill").font(.title2)
        Text(title).font(.body.weight(.medium))
        Spacer()
        Text(ListeningTime.clock(point.bookMs)).font(.headline.monospacedDigit())
      }
      .frame(minHeight: 44).contentShape(Rectangle())
    }
  }

  private func showBookmarks(at position: Position? = nil) {
    guard !player.awaitingPosition, let book = player.book else { return }
    if let position, book.timeline?.contains(position) != true { return }
    bookmarkBook = book
    captured = position
    panel = .bookmarks
  }

  private func showTimeJump() {
    guard !player.awaitingPosition, let timeline = player.timeline else { return }
    captured = timeline.position(at: player.displayedMs)
    panel = .jump
  }

  private func tool(_ label: String, icon: String, action: @escaping @MainActor () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 20, weight: .medium))
        .frame(maxWidth: .infinity, minHeight: 49).contentShape(Rectangle())
    }
    .foregroundStyle(Color.ink).accessibilityLabel(label)
  }
}
