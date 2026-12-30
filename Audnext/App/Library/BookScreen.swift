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
  @State private var requestID = ReaderID()
  @State private var onlineBook: BookDetail?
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
  private var detail: BookDetail? { reader.online ? onlineBook : localCopy?.book }
  private struct LoadKey: Hashable {
    let id: ReaderID
    let online: Bool
    let local: ReaderID?
  }
  @State private var progress: ReadingProgress?
  private var completion: Completion? { reader.progress.completions[id] }
  @State private var problem: String?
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
          if let problem { StatusLine(problem) { Task { await load() } }.padding(.horizontal, 18) }
          if let book = detail {
            VStack(alignment: .leading, spacing: 14) {
              BookHeader(book: book)
              if let shared, shared.atMs != nil, !ignoredPosition {
                sharedMoment(shared, book: book)
              }
              AlbumControls(
                book: book,
                savedMs: savedMs,
                local: localCopy?.id ?? (localDirectory ? book.mediaVersionId : nil),
                completed: completion?.completed == true
              )
              if reader.online {
                BookDownload(book: book, usingLocal: localCopy != nil, startMs: savedMs)
              } else {
                if let parts = localCopy?.selection {
                  Label("离线收听 · 本机已下载 \(parts.ready.count) 集", systemImage: "iphone")
                    .font(.subheadline).foregroundStyle(Color.muted)
                } else {
                  Label("离线收听 · 本机副本", systemImage: "iphone").font(.subheadline).foregroundStyle(Color.muted)
                }
              }
              if let introduction {
                BookIntroduction(text: introduction, space: id) {
                  proxy.scrollTo(AlbumAnchor.introduction, anchor: .top)
                }
                .id(AlbumAnchor.introduction)
              }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
            AlbumSections(
              book: book,
              position: savedMs,
              refresh: revision,
              selection: $tab,
              localOnly: Binding(get: { localDirectory }, set: { directoryChoice = $0 }),
              outer: proxy
            ) {
              sheet = .chapters
            }.id(book.mediaVersionId)
          } else if problem == nil {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 100)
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
    .refreshable {
      await load(); revision += 1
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
      if let book = detail {
        switch option {
        case .share: ShareBookSheet(book: book, at: currentMs)
        case .feedback: FeedbackComposer(topic: FeedbackTopic(book))
        case .chapters: ChapterSheet(book: book, position: currentMs, preferLocal: localDirectory)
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
  }

  private func sharedMoment(_ link: BookLink, book: BookDetail) -> some View {
    HStack {
      if let point = link.point(in: book.timeline) {
        let available = reader.online || reader.downloads.hasPosition(point, item: id)
        Button {
          ignoredPosition = true
          reader.play(PlayRequest(id, title: book.title, position: point, download: localCopy?.id))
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
    if let position = progress?.position, detail?.timeline?.contains(position) == true { return position.bookMs }
    return 0
  }

  private func load() async {
    let token = ReaderID()
    requestID = token
    if !reader.online {
      guard let copy = localCopy else {
        problem = "找不到许可有效的本机副本。请联网后重试。"
        introduction = nil
        return
      }
      introduction = BookDetail.cleanIntroduction(copy.book.description)
      problem = nil
      return
    }
    let before = reader.library.changes
    do {
      async let head = reader.api.book(id)
      async let position = try? reader.api.progress(id)
      async let status = try? reader.api.completion(id)
      let value = try await head
      try Task.checkCancellation()
      guard requestID == token else { return }
      introduction = BookDetail.cleanIntroduction(value.description)
      onlineBook = value
      reader.downloads.observePermissions(value)
      if before == reader.library.changes { reader.library.refreshFavorite(value) }
      let metadata = await (position, status)
      guard requestID == token, !Task.isCancelled else { return }
      progress = metadata.0
      if !changing, let value = metadata.1 { reader.progress.observeCompletion(value) }
      problem = nil
    } catch {
      guard !Task.isCancelled, requestID == token else { return }
      if (error as? ReaderError)?.removesPreview == true {
        onlineBook = nil
        introduction = nil
        progress = nil
      }
      problem = ReaderError.message(error)
    }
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
          reader.play(PlayRequest(id, title: book.title, download: local))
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

private struct BookHeader: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  let book: BookDetail

  var body: some View {
    let layout =
      type.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 20))
    layout {
      BookArtwork(cover: book.cover, title: book.title, size: 480, radius: 16)
        .frame(width: 128, height: 160)
        .shadow(color: .black.opacity(0.16), radius: 10, y: 6)
      VStack(alignment: .leading, spacing: 9) {
        Text(book.title).font(.title2.bold()).foregroundStyle(Color.ink).textSelection(.enabled)
        if let subtitle = book.bibliography?.subtitle, !subtitle.isEmpty {
          Text(subtitle).font(.subheadline).foregroundStyle(Color.muted).lineLimit(3)
        }
        people(book.authors, .authors)
        people(book.narrators, .narrators)
        people(book.series, .series)
        if let genres = book.bibliography?.genres, !genres.isEmpty {
          Text(genres.prefix(3).joined(separator: " · ")).font(.caption).foregroundStyle(Color.muted).lineLimit(2)
        }
        Label(ListeningTime.duration(book.durationMs), systemImage: "clock")
          .font(.caption).foregroundStyle(Color.muted)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private func people(_ names: [NamedEntity], _ kind: EntityKind) -> some View {
    if let first = names.first {
      let label = Text(kind.label + "  " + names.map(\.name).joined(separator: "、"))
        .font(.subheadline).multilineTextAlignment(.leading)
      if !reader.online {
        label.foregroundStyle(Color.muted).lineLimit(2)
      } else if names.count == 1 {
        NavigationLink(value: route(first, kind: kind)) { label }
      } else {
        Menu {
          ForEach(names) { name in NavigationLink(name.name, value: route(name, kind: kind)) }
        } label: {
          label.lineLimit(2)
        }
      }
    }
  }

  private func route(_ person: NamedEntity, kind: EntityKind) -> ReaderRoute {
    .catalog(person.name, CatalogFilter(sort: kind == .series ? .volume : .title, entity: person.id, kind: kind))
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
