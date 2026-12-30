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

struct AlbumTabBar: View {
  @Binding var selection: AlbumTab
  var docked = false
  var reveal: @MainActor () -> Void = {}

  var body: some View {
    HStack(spacing: 8) {
      Picker("专辑内容", selection: $selection) {
        ForEach(AlbumTab.allCases, id: \.self) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }.pickerStyle(.segmented)
      if docked { SymbolButton("返回专辑信息", "arrow.up.to.line") { reveal() } }
    }.frame(minHeight: 52).padding(.horizontal, 18)
  }
}

/// Equatable arrays share storage between renders. A corrected directory on
/// the same edition invalidates search indices without resetting the pane.
struct ChapterLookup: Equatable {
  let query: ChapterSearch
  let timeline: Timeline
}

/// Keep a single overview and tab control in the outer scroll view. All
/// visited panes keep their own scroll view, including empty/loading states.
struct AlbumSections: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  let book: BookDetail
  let browsing: Bool
  let position: Int64
  let refresh: Int
  @Binding var selection: AlbumTab
  @Binding var localOnly: Bool
  @State private var filtered: [Int] = []
  @State private var applied: ChapterLookup?
  let outer: ScrollViewProxy
  let openChapters: () -> Void
  @State private var visited: Set<AlbumTab> = [.chapters]
  @State private var docked = false

  var body: some View {
    VStack(spacing: 0) {
      AlbumTabBar(selection: $selection, docked: docked) { revealOverview() }
      ZStack(alignment: .top) {
        ForEach(AlbumTab.allCases, id: \.self) { tab in
          if visited.contains(tab) || tab == selection {
            pane(tab)
          }
        }
      }
    }
    .onChange(of: browsing) { _, _ in
      if docked { outer.scrollTo(AlbumAnchor.sections, anchor: .top) }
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

  private func pane(_ tab: AlbumTab) -> some View {
    AlbumPane(docked: docked, revealOverview: revealOverview) { inner in
      content(for: tab, proxy: inner)
    }
    .opacity(tab == selection ? 1 : 0)
    .accessibilityHidden(tab != selection)
    .allowsHitTesting(tab == selection)
  }

  @ViewBuilder
  private func content(for tab: AlbumTab, proxy: ScrollViewProxy) -> some View {
    switch tab {
    case .chapters:
      if let timeline = book.timeline {
        directory(timeline, proxy: proxy)
      } else {
        ContentUnavailableView("暂无可用音频", systemImage: "waveform.slash")
      }
    case .bookmarks:
      if browsing {
        ContentUnavailableView("联网刷新后查看书签", systemImage: "bookmark")
      } else {
        BookmarkSheet(book: book, embedded: true, refresh: refresh, albumPosition: position)
      }
    case .related:
      if browsing {
        ContentUnavailableView("联网刷新后查看相关作品", systemImage: "books.vertical")
      } else {
        RelatedBooks(book: book, refresh: refresh)
      }
    }
  }

  private func revealOverview() {
    withAnimation(motion ? .easeOut(duration: 0.25) : nil) { outer.scrollTo(AlbumAnchor.top, anchor: .top) }
  }

  private func directory(_ timeline: Timeline, proxy: ScrollViewProxy) -> some View {
    let local = browsing ? nil : reader.downloads.localTracks(in: book)
    let onDevice = !browsing && (!reader.online || localOnly)
    let available: Set<Int>? = localOnly ? (local == nil ? [] : local?.available) : nil
    let lookup = available.map {
      ChapterLookup(query: ChapterSearch(term: "", reversed: false, available: $0), timeline: timeline)
    }
    return LazyVStack(spacing: 6) {
      if local?.available != nil || (reader.online && (local != nil || localOnly)) {
        Toggle(isOn: $localOnly) {
          Label("仅看本机可听", systemImage: "iphone")
        }.font(.subheadline).frame(minHeight: 44)
      }
      HStack(spacing: 10) {
        Text("共 \(available == nil ? timeline.sections.count : filtered.count) 集")
          .font(.subheadline).foregroundStyle(Color.muted)
        Spacer()
        let same =
          reader.player.book?.id == book.id && reader.player.timeline?.mediaVersionId == timeline.mediaVersionId
        if let chapter = same ? reader.player.chapter : timeline.chapter(at: position),
          position > 0 || same, !onDevice || reader.downloads.hasChapter(chapter, in: book)
        {
          Button("定位", systemImage: "scope") {
            withAnimation(motion ? .easeOut(duration: 0.25) : nil) {
              outer.scrollTo(AlbumAnchor.sections, anchor: .top)
              proxy.scrollTo(chapter.id, anchor: .center)
            }
          }
        }
        Button("搜索章节", systemImage: "magnifyingglass", action: openChapters)
      }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
      if let lookup {
        if lookup != applied {
          ProgressView().frame(minHeight: 52)
        } else if filtered.isEmpty {
          Text(local == nil ? "本机副本暂不可用，请检查离线许可。" : "已下载音轨中没有章节起点，可从批量选集播放。")
            .font(.subheadline).foregroundStyle(Color.muted)
        } else {
          ForEach(filtered, id: \.self) { index in
            if timeline.sections.indices.contains(index) { row(timeline, index: index, onDevice: onDevice) }
          }
        }
      } else {
        ForEach(timeline.sections.indices, id: \.self) { index in
          row(timeline, index: index, onDevice: onDevice)
        }
      }
    }
    .task(id: lookup) {
      guard let lookup, lookup != applied else { return }
      guard let found = try? await lookup.query.results(in: timeline), !Task.isCancelled else { return }
      filtered = found
      applied = lookup
    }
  }

  private func row(_ timeline: Timeline, index: Int, onDevice: Bool) -> some View {
    let chapter = timeline.sections[index]
    return Button {
      let point = timeline.position(at: chapter.startMs)
      reader.play(
        PlayRequest(
          book.id,
          title: book.title,
          position: point,
          download: onDevice ? timeline.mediaVersionId : nil,
          fromDirectory: true
        ),
        preview: AlbumPreview(book)
      )
    } label: {
      ChapterRow(book: book, chapter: chapter, number: index + 1, progress: position, browsing: browsing)
    }
    .buttonStyle(.plain)
    .disabled(
      browsing || !book.canPlay || !reader.rules.webPlayback
        || (onDevice && !reader.downloads.hasChapter(chapter, in: book))
    )
    .id(chapter.id)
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
