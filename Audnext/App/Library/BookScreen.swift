import SwiftUI

struct BookScreen: View {
  let id: ReaderID
  let shared: BookLink?
  let version: ReaderID?
  let preview: AlbumPreview?
  @State private var ignoredPosition = false
  @State private var directoryChoice: Bool?
  private var localDirectory: Bool {
    LocalTracks.useInAlbum(
      online: reader.online,
      preferred: version,
      choice: directoryChoice,
      licensed: onlineBook.flatMap { reader.downloads.localTracks(in: $0) }
    )
  }

  init(
    id: ReaderID,
    shared: BookLink? = nil,
    version: ReaderID? = nil,
    preview: AlbumPreview? = nil,
    initialTab: AlbumTab = .chapters
  ) {
    self.id = id
    self.shared = shared
    self.version = version
    self.preview = preview?.id == id ? preview : nil
    _tab = State(initialValue: initialTab)
  }

  @Environment(ReaderContext.self) private var reader
  @State private var tab: AlbumTab
  @State private var revision = 0
  @State private var introduction: String?
  @Environment(\.scenePhase) private var phase
  @State private var page = AlbumPage()
  private var onlineBook: BookDetail? { page.live }
  private var localCopy: OfflineBook? {
    if reader.online {
      guard localDirectory, let onlineBook, let local = reader.downloads.localTracks(in: onlineBook) else {
        return nil
      }
      return reader.downloads.books[local.version]
    }
    return reader.downloads.localMatch(
      PlayRequest(id, title: "", download: version ?? onlineBook?.mediaVersionId ?? preview?.version)
    )
  }
  private var detail: BookDetail? {
    guard !page.restricted else { return nil }
    return reader.online ? onlineBook : localCopy?.book
  }
  private var display: BookDetail? { detail ?? page.snapshot?.book }
  private var temporaryCopy: OfflineBook? {
    guard reader.online, reader.rules.webPlayback else { return nil }
    return page.localAlternative(id, version: version, preview: preview, downloads: reader.downloads)
  }
  private var header: AlbumPreview? {
    if let display { return AlbumPreview(display) }
    if let temporaryCopy { return AlbumPreview(temporaryCopy.book) }
    return page.restricted ? nil : preview
  }
  private struct LoadKey: Hashable {
    let id: ReaderID
    let online: Bool
    let local: ReaderID?
  }
  private var completion: Completion? { reader.progress.completions[id] }
  @State private var sheet: Options?
  @State private var changing = false
  private enum Options: String, Identifiable {
    case bookmarks, chapters, skip, list, tracks, history, feedback, share
    var id: String { rawValue }
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Color.clear.frame(height: 0).id(AlbumAnchor.top)
          if let header { BookHeader(preview: header, book: display, browsing: detail == nil) }
          overview(proxy)
          if let book = display {
            AlbumSections(
              book: book,
              browsing: detail == nil,
              position: savedMs,
              refresh: revision,
              selection: $tab,
              localOnly: Binding(get: { detail != nil && localDirectory }, set: { directoryChoice = $0 }),
              outer: proxy
            ) {
              sheet = .chapters
            }.id(book.mediaVersionId)
          } else if !page.restricted {
            AlbumTabBar(selection: $tab)
            if page.problem == nil {
              ProgressView("正在读取" + tab.rawValue).font(.subheadline)
                .frame(maxWidth: .infinity).padding(.vertical, 34)
            }
          }
        }
      }
      .coordinateSpace(name: id)
      .simultaneousGesture(
        DragGesture(minimumDistance: 30).onEnded { value in
          guard value.startLocation.x > 24 else { return }
          let next = tab.moved(by: value.translation)
          if next != tab { tab = next }
        }
      )
    }
    .readerPage("专辑详情")
    .task(id: LoadKey(id: id, online: reader.online, local: reader.online ? nil : localCopy?.id)) { await load() }
    .refreshable { await retry() }
    .task(id: display?.description) {
      let text = await AlbumPage.introduction(display?.description)
      if !Task.isCancelled { introduction = text }
    }
    .task(id: page.snapshot?.savedAt) {
      guard let saved = page.snapshot?.savedAt else { return }
      let remaining = max(0, AlbumSnapshot.lifetime + saved.timeIntervalSinceNow)
      try? await Task.sleep(for: .seconds(min(remaining, AlbumSnapshot.lifetime)))
      if !Task.isCancelled { page.expire() }
    }
    .onChange(of: phase) { _, value in if value == .active { page.expire() } }
    .onChange(of: reader.library.previewReset) { _, _ in page.checkCache(reader.library) }
    .onChange(of: reader.library.restrictions) { _, _ in invalidate() }
    .onChange(of: reader.library.deniedBooks[id]) { _, _ in invalidate() }
    .onChange(of: display?.mediaVersionId) { prior, next in
      if prior != nil && prior != next {
        directoryChoice = nil
        sheet = nil
      }
    }
    .onChange(of: detail == nil) { _, browsing in
      if browsing && sheet != .chapters { sheet = nil }
    }
    .toolbar {
      if let book = detail {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            sheet = .bookmarks
          } label: {
            Image(systemName: "bookmark")
          }.accessibilityLabel("书签")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            if reader.online {
              if !reader.site.origin.isLocalHTTP {
                Button("分享书籍", systemImage: "square.and.arrow.up") { sheet = .share }
              }
              Button("收听记录", systemImage: "clock.arrow.circlepath") { sheet = .history }
              Button("加入书单", systemImage: "text.badge.plus") { sheet = .list }
            }
            if book.timeline != nil,
              (reader.online && reader.rules.collectionTracks == true) || (book.canPlay && reader.rules.webPlayback)
            {
              Button("批量选集", systemImage: "checklist") { sheet = .tracks }
            }
            if book.canPlay && reader.rules.webPlayback {
              QueueActions(entries: { [PlayRequest(book.id, title: book.title, download: localCopy?.id)] })
              Button("跳过片头片尾", systemImage: "forward.end") { sheet = .skip }
            }
            if reader.online {
              Button("书目反馈", systemImage: "text.bubble") { sheet = .feedback }
            }
            if reader.online, let completion {
              Button(
                completion.completed ? "取消听完标记" : "标记为听完",
                systemImage: completion.completed ? "arrow.uturn.backward" : "checkmark.circle"
              ) {
                Task { await toggle(completion) }
              }.disabled(changing)
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.accessibilityLabel("专辑操作")
        }
      }
    }
    .onChange(of: sheet) { previous, _ in if previous == .bookmarks { revision += 1 } }
    .sheet(item: $sheet) { option in
      if option == .chapters, let book = display {
        ChapterSheet(
          book: book,
          position: currentMs,
          preferLocal: detail != nil && localDirectory,
          browsing: detail == nil
        )
      } else if let book = detail {
        switch option {
        case .share: ShareBookSheet(book: book, at: currentMs)
        case .feedback: FeedbackComposer(topic: FeedbackTopic(book))
        case .chapters: EmptyView()
        case .bookmarks: BookmarkSheet(book: book, albumPosition: currentMs)
        case .history: ListeningHistorySheet(book: book)
        case .skip: SkipEditor(item: id, downloaded: localCopy?.skip)
        case .list: AddToCollection(members: [CollectionMember(id)])
        case .tracks:
          if let timeline = book.timeline {
            TrackPicker(book: book, timeline: timeline, preferLocal: localDirectory, startMs: currentMs)
          }
        }
      }
    }
    .modifier(AlbumAccent(cover: header?.cover))
  }

  private func sharedMoment(_ link: BookLink, book: BookDetail) -> some View {
    HStack {
      if let point = link.point(in: book.timeline) {
        let available = reader.online || reader.downloads.hasPosition(point, item: id)
        Button {
          ignoredPosition = true
          reader.play(
            PlayRequest(id, title: book.title, position: point, download: localCopy?.id),
            preview: AlbumPreview(book)
          )
        } label: {
          Label(
            available ? "从分享位置 \(ListeningTime.clock(point.bookMs)) 收听" : "分享位置尚未下载",
            systemImage: available ? "play.circle" : "icloud.slash"
          )
        }
        .disabled(!available || !book.canPlay || !reader.rules.webPlayback)
      } else {
        Text("分享位置已失效，音频版本可能已更新。").foregroundStyle(Color.muted)
      }
      Spacer(minLength: 4)
      SymbolButton("忽略分享位置", "xmark") { ignoredPosition = true }
    }
    .font(.subheadline.weight(.medium)).padding(.leading, 14)
    .background(Color.mist, in: RoundedRectangle(cornerRadius: 14))
  }

  private var currentMs: Int64 {
    if reader.player.book?.id == id, reader.player.timeline?.mediaVersionId == detail?.mediaVersionId {
      return reader.player.displayedMs
    }
    return savedMs
  }

  private var savedMs: Int64 {
    if let copy = localCopy, let saved = reader.downloads.positions[copy.id],
      copy.manifest.timeline.contains(saved.position)
    {
      return saved.position.bookMs
    }
    if let position = page.progress?.position, display?.timeline?.contains(position) == true { return position.bookMs }
    if page.progress == nil, let display, let preview, preview.matches(display), let time = preview.positionMs {
      return time
    }
    return 0
  }

  private func overview(_ proxy: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      if let problem = page.problem {
        StatusLine(problem) { Task { await retry() } }
      }
      if let book = detail {
        if let shared, shared.atMs != nil, !ignoredPosition { sharedMoment(shared, book: book) }
        AlbumControls(
          book: book,
          savedMs: savedMs,
          local: localCopy?.id ?? (localDirectory ? book.mediaVersionId : nil),
          completed: completion?.completed == true
        )
        if reader.online {
          BookDownload(book: book, usingLocal: localCopy != nil, startMs: savedMs)
        } else if let parts = localCopy?.selection {
          Label("离线收听 · 本机已下载 \(parts.ready.count) 集", systemImage: "iphone")
            .font(.subheadline).foregroundStyle(Color.muted)
        } else {
          Label("离线收听 · 本机副本", systemImage: "iphone").font(.subheadline).foregroundStyle(Color.muted)
        }
      } else if let copy = temporaryCopy {
        Button {
          reader.play(PlayRequest(id, title: copy.book.title, download: copy.id))
        } label: {
          Label("播放已下载", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        Text(
          copy.selection.map { "本机可听 \($0.ready.count) 集，联网后可刷新完整目录。" }
            ?? "使用本机已下载的整本音频。"
        )
        .font(.subheadline).foregroundStyle(Color.muted)
      } else if display != nil, page.loading {
        HStack(spacing: 12) {
          ProgressView().controlSize(.small)
          Text("正在刷新详情，可先浏览目录").font(.subheadline).foregroundStyle(Color.muted)
        }.frame(minHeight: 44)
      }
      if display != nil, let introduction {
        BookIntroduction(text: introduction, space: id) {
          proxy.scrollTo(AlbumAnchor.introduction, anchor: .top)
        }.id(AlbumAnchor.introduction)
      }
    }
    .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
  }

  private func invalidate() {
    sheet = nil
    introduction = nil
    page.invalidate()
  }

  private func retry() async {
    if !reader.online { await reader.resumeNetwork() }
    guard !Task.isCancelled else { return }
    await load()
    revision += 1
  }

  private func load() async {
    await page.load(
      id,
      preview: preview,
      library: reader.library,
      online: reader.online,
      hasLocal: !reader.online && localCopy != nil,
      permissions: { reader.downloads.observePermissions($0) },
      completion: { if !changing { reader.progress.observeCompletion($0) } }
    )
  }

  private func toggle(_ current: Completion) async {
    changing = true
    defer { changing = false }
    do {
      reader.player.manualCompletion(id)
      _ = try await reader.progress.toggleCompletion(current)
      reader.message = current.completed ? "已取消听完标记。" : "已标记为听完。"
    } catch {
      if let latest = try? await reader.api.completion(id) { reader.progress.observeCompletion(latest) }
      reader.message = ReaderError.message(error)
    }
  }
}

private struct AlbumControls: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  let savedMs: Int64
  let local: ReaderID?
  let completed: Bool

  var body: some View {
    let id = book.id
    let player = reader.player
    let active = player.book?.id == id && player.timeline?.mediaVersionId == book.mediaVersionId
    let currentMs = active ? player.clockMs : savedMs
    let favorite = reader.library.favorites[id] ?? book.favorite
    let canPlay =
      book.canPlay && reader.rules.webPlayback
      && (local == nil || reader.downloads.localTracks(in: book)?.version == local)
    let resume = currentMs > 0 && currentMs < (book.durationMs ?? 0)
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        Button {
          reader.play(PlayRequest(id, title: book.title, download: local), preview: AlbumPreview(book, at: currentMs))
        } label: {
          Label(
            local == nil ? (resume ? "继续收听" : "开始收听") : (resume ? "本机续听" : "本机播放"),
            systemImage: "play.fill"
          )
        }
        .buttonStyle(PrimaryButtonStyle()).disabled(!canPlay)
        if reader.online {
          Button {
            Task {
              do { try await reader.library.setFavorite(!favorite, item: id) } catch {
                reader.message = ReaderError.message(error)
              }
            }
          } label: {
            VStack(spacing: 2) {
              Image(systemName: favorite ? "books.vertical.fill" : "books.vertical")
              Text(favorite ? "已收藏" : "收藏").font(.caption2)
            }
            .foregroundStyle(Color.forest)
            .frame(width: 68, height: 52)
            .background(Color.foam, in: RoundedRectangle(cornerRadius: 17))
          }
          .disabled(reader.library.changing.contains(CollectionMember(id)))
          .accessibilityLabel(favorite ? "取消整书收藏" : "收藏整本书")
        }
      }
      if !canPlay {
        StatusLine(book.availability == "processing" ? "音频处理中，请稍后再试。" : "当前站点或账号未开放这本书的播放权限。")
      } else if resume {
        HStack {
          ProgressView(value: ListeningTime.fraction(currentMs, of: book.durationMs))
          Text("听到 \(ListeningTime.clock(currentMs))").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
        }
      } else if completed {
        Label("已听完", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.forest)
      }
    }
  }
}

private struct BookIntroduction: View {
  @Environment(\.readerMotion) private var motion
  let text: String
  let space: ReaderID
  let reveal: () -> Void
  @State private var expanded = true
  @State private var fullHeight: CGFloat = 0
  @State private var shortHeight: CGFloat = 0
  @State private var above = false

  private var collapsible: Bool { shortHeight > 0 && fullHeight > shortHeight + 1 }

  private var content: some View {
    Text(text).font(.subheadline).foregroundStyle(Color.muted).lineSpacing(5)
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  var body: some View {
    Group {
      if collapsible {
        Button {
          withAnimation(motion ? .easeInOut(duration: 0.22) : nil) {
            if expanded && above { reveal() }
            expanded.toggle()
          }
        } label: {
          block
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "收起简介" : "展开简介")
        .contextMenu {
          Button("复制简介", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
        }
      } else {
        block.textSelection(.enabled)
      }
    }
    .onGeometryChange(for: Bool.self) {
      $0.frame(in: .named(space)).minY < -1
    } action: {
      above = $0
    }
  }

  private var block: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("简介").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
        Spacer()
        if collapsible {
          Label(expanded ? "收起简介" : "展开简介", systemImage: expanded ? "chevron.up" : "chevron.down")
            .font(.subheadline.weight(.medium)).foregroundStyle(Color.forest)
        }
      }.frame(minHeight: 36)
      content.lineLimit(expanded ? nil : 4).fixedSize(horizontal: false, vertical: true)
        .background {
          content.lineLimit(4).fixedSize(horizontal: false, vertical: true).hidden()
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              shortHeight = $0
            }
        }.background {
          content.fixedSize(horizontal: false, vertical: true).hidden()
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              fullHeight = $0
            }
        }
    }.contentShape(Rectangle())
  }
}
