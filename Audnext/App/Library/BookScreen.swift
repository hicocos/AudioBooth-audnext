import SwiftUI

struct BookScreen: View {
  let id: ReaderID
  let shared: BookLink?
  @State private var ignoredPosition = false

  init(id: ReaderID, shared: BookLink? = nil) {
    self.id = id
    self.shared = shared
  }

  @Environment(ReaderContext.self) private var reader
  @State private var detail: BookDetail?
  @State private var progress: ReadingProgress?
  @State private var completion: Completion?
  @State private var problem: String?
  @State private var sheet: Options?
  @State private var changing = false
  private enum Options: String, Identifiable {
    case bookmarks, chapters, skip, list, tracks, history, feedback, share
    var id: String { rawValue }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        if let problem { StatusLine(problem) { Task { await load() } } }
        if let book = detail {
          BookHeader(book: book)
          if let shared, shared.atMs != nil, !ignoredPosition {
            sharedMoment(shared, book: book)
          }
          controls(book)
          BookDownload(book: book)
          if let summary = BookDetail.cleanIntroduction(book.description) {
            BookIntroduction(text: summary)
          }
          if let timeline = book.timeline {
            contents(book, timeline: timeline)
          } else {
            ContentUnavailableView("暂无可用音频", systemImage: "waveform.slash")
          }
          if reader.online {
            RelatedBooks(book: book)
          }
        } else if problem == nil {
          ProgressView().frame(maxWidth: .infinity).padding(.top, 100)
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 18)
    }
    .readerPage("专辑详情")
    .task(id: id) { await load() }
    .refreshable { await load() }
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
            if !reader.site.origin.isLocalHTTP { Button("分享书籍", systemImage: "square.and.arrow.up") { sheet = .share } }
            Button("收听记录", systemImage: "clock.arrow.circlepath") { sheet = .history }
            Button("加入书单", systemImage: "text.badge.plus") { sheet = .list }
            if book.timeline != nil, reader.rules.collectionTracks == true || (book.canPlay && reader.rules.webPlayback)
            {
              Button("批量选集", systemImage: "checklist") { sheet = .tracks }
            }
            if book.canPlay && reader.rules.webPlayback {
              Button("加入待播", systemImage: "text.append") { reader.enqueue(PlayRequest(book.id, title: book.title)) }
              Button("跳过片头片尾", systemImage: "forward.end") { sheet = .skip }
            }
            if reader.online {
              Button("书目反馈", systemImage: "text.bubble") { sheet = .feedback }
            }
            if let completion {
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
    .sheet(item: $sheet) { option in
      if let book = detail {
        switch option {
        case .share: ShareBookSheet(book: book, at: currentMs)
        case .feedback: FeedbackComposer(topic: FeedbackTopic(book))
        case .chapters: ChapterSheet(book: book, position: currentMs)
        case .bookmarks: BookmarkSheet(book: book)
        case .history: ListeningHistorySheet(book: book)
        case .skip: SkipEditor(item: id)
        case .list: AddToCollection(members: [CollectionMember(id)])
        case .tracks:
          if let timeline = book.timeline { TrackPicker(book: book, timeline: timeline) }
        }
      }
    }
  }

  private func sharedMoment(_ link: BookLink, book: BookDetail) -> some View {
    HStack {
      if let point = link.point(in: book.timeline) {
        Button {
          ignoredPosition = true
          reader.play(PlayRequest(id, title: book.title, position: point))
        } label: {
          Label("从分享位置 \(ListeningTime.clock(point.bookMs)) 收听", systemImage: "play.circle")
        }
        .disabled(!book.canPlay || !reader.rules.webPlayback)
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
      return reader.player.positionMs
    }
    if let position = progress?.position, detail?.timeline?.contains(position) == true { return position.bookMs }
    return 0
  }

  @ViewBuilder
  private func controls(_ book: BookDetail) -> some View {
    let favorite = reader.library.favorites[id] ?? book.favorite
    let canPlay = book.canPlay && reader.rules.webPlayback
    let resume = currentMs > 0 && currentMs < (book.durationMs ?? 0)
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        Button {
          reader.play(PlayRequest(id, title: book.title))
        } label: {
          Label(resume ? "继续收听" : "开始收听", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle()).disabled(!canPlay)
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
      if !canPlay {
        StatusLine(book.availability == "processing" ? "音频处理中，请稍后再试。" : "当前站点或账号未开放这本书的播放权限。")
      } else if resume {
        HStack {
          ProgressView(value: ListeningTime.fraction(currentMs, of: book.durationMs))
          Text("听到 \(ListeningTime.clock(currentMs))").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
        }
      } else if completion?.completed == true {
        Label("已听完", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.forest)
      }
    }
  }

  @ViewBuilder
  private func contents(_ book: BookDetail, timeline: Timeline) -> some View {
    let active = timeline.chapterIndex(at: currentMs)
    let first = min(max(0, (active ?? 0) - 1), max(0, timeline.sections.count - 6))
    VStack(spacing: 6) {
      HStack {
        Text("目录").font(.title3.bold()).foregroundStyle(Color.ink)
        Text("\(timeline.sections.count) 集").font(.subheadline).foregroundStyle(Color.muted)
        Spacer()
        Button("全部章节") { sheet = .chapters }.font(.subheadline.weight(.medium))
      }.padding(.bottom, 6)
      ForEach(first..<min(first + 6, timeline.sections.count), id: \.self) { index in
        let chapter = timeline.sections[index]
        Button {
          let point = timeline.position(at: chapter.startMs)
          reader.play(PlayRequest(id, title: book.title, position: point, fromDirectory: true))
        } label: {
          ChapterRow(book: book, chapter: chapter, number: index + 1, progress: currentMs)
        }
        .buttonStyle(.plain)
        .disabled(!book.canPlay || !reader.rules.webPlayback)
      }
    }
  }

  private func load() async {
    do {
      async let head = reader.api.book(id)
      async let position = try? reader.api.progress(id)
      async let status = try? reader.api.completion(id)
      let value = try await head
      try Task.checkCancellation()
      detail = value
      reader.downloads.observePermissions(value)
      reader.library.refreshFavorite(value)
      progress = await position
      completion = await status
      problem = nil
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }

  private func toggle(_ current: Completion) async {
    changing = true
    defer { changing = false }
    do {
      completion = try await reader.api.toggleCompletion(current)
      reader.library.changes += 1
      reader.message = current.completed ? "已取消听完标记。" : "已标记为听完。"
    } catch {
      completion = try? await reader.api.completion(id)
      reader.message = ReaderError.message(error)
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
      if names.count == 1 {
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

private struct RelatedBooks: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  @State private var results: [BookSummary] = []

  private var category: (String, CatalogFilter)? {
    if let series = book.series.first {
      return ("同系列书目", CatalogFilter(library: book.libraryId, sort: .volume, entity: series.id, kind: .series))
    }
    if let author = book.authors.first {
      return ("同作者书目", CatalogFilter(library: book.libraryId, entity: author.id, kind: .authors))
    }
    if let narrator = book.narrators.first {
      return ("同演播书目", CatalogFilter(library: book.libraryId, entity: narrator.id, kind: .narrators))
    }
    return nil
  }

  var body: some View {
    VStack(spacing: 0) {
      if let (title, filter) = category, !results.isEmpty {
        BookRail(title: title, books: results, route: .catalog(title, filter))
      } else {
        Color.clear.frame(height: 1)
      }
    }
    .task(id: book.id) {
      results = []
      guard let (_, filter) = category, let page = try? await reader.api.books(filter), !Task.isCancelled else {
        return
      }
      results = Array(page.items.filter { $0.id != book.id }.prefix(8))
    }
  }
}

private struct BookIntroduction: View {
  @Environment(\.readerMotion) private var motion
  let text: String
  @State private var expanded = false
  @State private var fullHeight: CGFloat = 0
  @State private var shortHeight: CGFloat = 0

  private var content: some View {
    Text(text).font(.subheadline).foregroundStyle(Color.muted).lineSpacing(5)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionTitle("简介")
      content.lineLimit(expanded ? nil : 4).textSelection(.enabled)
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
      if fullHeight > shortHeight + 1 {
        Button(expanded ? "收起简介" : "展开简介", systemImage: expanded ? "chevron.up" : "chevron.down") {
          withAnimation(motion ? .easeInOut(duration: 0.22) : nil) { expanded.toggle() }
        }.font(.subheadline.weight(.medium)).frame(minHeight: 38)
      }
    }
  }
}
