import SwiftUI

enum AlbumAnchor: Hashable, Sendable {
  case top, introduction, sections, pane
}

enum AlbumTab: String, CaseIterable {
  case chapters = "目录"
  case bookmarks = "书签"
  case related = "相关作品"

  func moved(by translation: CGSize) -> AlbumTab {
    guard abs(translation.width) > max(52, 1.7 * abs(translation.height)),
      let index = Self.allCases.firstIndex(of: self)
    else { return self }
    let next = index + (translation.width < 0 ? 1 : -1)
    return Self.allCases.indices.contains(next) ? Self.allCases[next] : self
  }
}

/// Keep a single overview and tab control in the outer scroll view. All
/// visited panes keep their own scroll view, including empty/loading states.
struct AlbumSections: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  let book: BookDetail
  let position: Int64
  let refresh: Int
  @Binding var selection: AlbumTab
  let outer: ScrollViewProxy
  let openChapters: () -> Void
  @State private var visited: Set<AlbumTab> = [.chapters]
  @State private var docked = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Picker("专辑内容", selection: $selection) {
          ForEach(AlbumTab.allCases, id: \.self) { tab in
            Text(tab.rawValue).tag(tab)
          }
        }.pickerStyle(.segmented)
        if docked { SymbolButton("返回专辑信息", "arrow.up.to.line") { revealOverview() } }
      }.frame(minHeight: 52).padding(.horizontal, 18)
      ZStack(alignment: .top) {
        ForEach(AlbumTab.allCases, id: \.self) { tab in
          if visited.contains(tab) || tab == selection {
            AlbumPane(docked: docked, revealOverview: revealOverview) { inner in
              switch tab {
              case .chapters:
                if let timeline = book.timeline {
                  directory(timeline, proxy: inner)
                } else {
                  ContentUnavailableView("暂无可用音频", systemImage: "waveform.slash")
                }
              case .bookmarks:
                BookmarkSheet(book: book, embedded: true, refresh: refresh, albumPosition: position)
              case .related:
                RelatedBooks(book: book, refresh: refresh)
              }
            }
            .opacity(tab == selection ? 1 : 0)
            .accessibilityHidden(tab != selection)
            .allowsHitTesting(tab == selection)
          }
        }
      }
    }
    .onChange(of: selection, initial: true) { _, new in visited.insert(new) }
    .containerRelativeFrame(.vertical, alignment: .top)
    .id(AlbumAnchor.sections)
    .onGeometryChange(for: Bool.self) {
      $0.frame(in: .named(book.id)).minY < 1
    } action: {
      docked = $0
    }
  }

  private func revealOverview() {
    withAnimation(motion ? .easeOut(duration: 0.25) : nil) { outer.scrollTo(AlbumAnchor.top, anchor: .top) }
  }

  private func directory(_ timeline: Timeline, proxy: ScrollViewProxy) -> some View {
    LazyVStack(spacing: 6) {
      HStack(spacing: 10) {
        Text("共 \(timeline.sections.count) 集").font(.subheadline).foregroundStyle(Color.muted)
        Spacer()
        let same =
          reader.player.book?.id == book.id && reader.player.timeline?.mediaVersionId == timeline.mediaVersionId
        if let chapter = same ? reader.player.chapter : timeline.chapter(at: position), position > 0 || same {
          Button("定位", systemImage: "scope") {
            withAnimation(motion ? .easeOut(duration: 0.25) : nil) {
              outer.scrollTo(AlbumAnchor.sections, anchor: .top)
              proxy.scrollTo(chapter.id, anchor: .center)
            }
          }
        }
        Button("搜索章节", systemImage: "magnifyingglass", action: openChapters)
      }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
      ForEach(timeline.sections.indices, id: \.self) { index in
        let chapter = timeline.sections[index]
        Button {
          let point = timeline.position(at: chapter.startMs)
          reader.play(
            PlayRequest(
              book.id,
              title: book.title,
              position: point,
              download: reader.online ? nil : timeline.mediaVersionId,
              fromDirectory: true
            )
          )
        } label: {
          ChapterRow(book: book, chapter: chapter, number: index + 1, progress: position)
        }
        .buttonStyle(.plain)
        .disabled(
          !book.canPlay || !reader.rules.webPlayback
            || (!reader.online && !reader.downloads.hasChapter(chapter, in: book))
        )
        .id(chapter.id)
      }
    }
  }
}

private struct AlbumPane<Content: View>: View {
  let docked: Bool
  let revealOverview: () -> Void
  @ViewBuilder let content: (ScrollViewProxy) -> Content
  @State private var pulling = false

  var body: some View {
    ScrollViewReader { inner in
      ScrollView {
        VStack(spacing: 0) {
          Color.clear.frame(height: 0).onGeometryChange(for: Bool.self) {
            $0.frame(in: .named(AlbumAnchor.pane)).minY > 36
          } action: {
            pulling = $0
          }
          content(inner)
        }
        .padding(.horizontal, 18).padding(.bottom, 24)
      }
      .coordinateSpace(name: AlbumAnchor.pane)
      .scrollDisabled(!docked)
      .simultaneousGesture(
        DragGesture(minimumDistance: 24).onEnded { drag in
          if docked && pulling && drag.translation.height > max(66, abs(drag.translation.width) * 1.5) {
            revealOverview()
          }
        }
      )
    }
  }
}

private struct RelatedBooks: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  let refresh: Int
  @State private var store = PageStore<BookSummary>()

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
    LazyVStack(spacing: 6) {
      if !reader.online {
        ContentUnavailableView("联网后查看相关作品", systemImage: "wifi.slash")
      } else if let (title, filter) = category {
        SectionTitle(title, route: .catalog(title, filter))
        BookResults(books: store.items, grid: false)
        PageFooter(store: store, empty: "暂无相关作品") { more in await load(filter, more: more) }
      } else {
        ContentUnavailableView("暂无相关作品", systemImage: "books.vertical")
      }
    }.task(id: reader.online ? refresh : nil) {
      guard reader.online, let (_, filter) = category else { return }
      await load(filter, more: false)
    }
  }

  private func load(_ filter: CatalogFilter, more: Bool) async {
    await store.load(more: more) { cursor in
      let page = try await reader.api.books(filter, cursor: cursor)
      return Page(items: page.items.filter { $0.id != book.id }, nextCursor: page.nextCursor)
    }
  }
}
