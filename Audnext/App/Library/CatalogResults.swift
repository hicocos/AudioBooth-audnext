import SwiftUI

struct CatalogResults: View {
  @Environment(ReaderContext.self) private var reader
  @Binding var filter: CatalogFilter
  var rememberSort = false
  @State private var store = CatalogPages<CatalogFilter, BookSummary>()
  @State private var requesting = false
  @State private var filtering = false

  var body: some View {
    VStack(spacing: 2) {
      controls
      CatalogViewport(store: store, query: filter, empty: "没有符合条件的书", load: load) {
        BookResults(
          books: store.items,
          grid: !reader.settings.showList,
          search: rememberSort ? LibrarySearch(filter.text, in: filter.library) : nil
        )
        if reader.rules.bookRequests == true, reader.online, !filter.text.isEmpty,
          store.loaded, store.problem == nil, store.items.isEmpty
        {
          Button("向站点求书", systemImage: "book.badge.plus") { requesting = true }.buttonStyle(.bordered)
        }
      }
    }
    .sheet(isPresented: $requesting) { FeedbackComposer(request: filter.text) }
    .sheet(isPresented: $filtering) {
      CatalogFilterSheet(initial: filter, options: availableSorts) { progress, sort in
        var value = filter
        value.listening = progress
        value.sort = availableSorts.contains(sort) ? sort : .title
        apply(value)
      }
    }
  }

  private func apply(_ value: CatalogFilter) {
    filter = value
    if rememberSort && value.text.isEmpty && (value.sort == .title || value.sort == .recent) {
      reader.settings.browseSort = value.sort
    }
  }

  private var controls: some View {
    HStack(spacing: 4) {
      ScrollView(.horizontal) {
        HStack(spacing: 4) {
          ForEach(availableSorts, id: \.self) { choice in
            let selected = choice == filter.sort
            Button {
              var value = filter
              value.sort = choice
              apply(value)
            } label: {
              HStack(spacing: 4) {
                if selected { Image(systemName: "arrow.up.arrow.down").font(.caption.bold()) }
                Text(choice.label)
              }.font(.subheadline.weight(selected ? .bold : .medium))
                .foregroundStyle(selected ? Color.forest : Color.ink)
                .padding(.horizontal, 9).frame(minHeight: 34)
                .background(selected ? Color.foam : Color.clear, in: Capsule())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
      }.scrollIndicators(.hidden)
      Button {
        filtering = true
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "slider.horizontal.3")
          Text(filter.listening == .all ? "筛选" : filter.listening.label)
        }.font(.subheadline.weight(.medium)).fixedSize().frame(minHeight: 44)
      }.accessibilityLabel("筛选与排序，\(filter.listening.label)")
      SymbolButton(
        reader.settings.showList ? "封面视图" : "列表视图",
        reader.settings.showList ? "square.grid.2x2" : "list.bullet.rectangle"
      ) {
        reader.settings.showList.toggle()
      }
    }.padding(.leading, 15).padding(.trailing, 9)
  }

  private var availableSorts: [CatalogFilter.Sort] {
    var options: [CatalogFilter.Sort] = [.title]
    if reader.rules.recentItemSort == true { options.append(.recent) }
    if !filter.text.isEmpty { options.insert(.relevance, at: 0) }
    if filter.kind == .series { options.insert(.volume, at: 0) }
    return options
  }

  private func load(_ move: PageMove) async {
    let requested = filter
    await store.load(requested, move: move) { cursor, numbered in
      try await reader.api.books(requested, cursor: cursor, numbered: numbered)
    }
  }
}

private struct CatalogFilterSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var sort: CatalogFilter.Sort
  @State private var progress: CatalogFilter.Listening
  let options: [CatalogFilter.Sort]
  let apply: (CatalogFilter.Listening, CatalogFilter.Sort) -> Void

  init(
    initial: CatalogFilter,
    options: [CatalogFilter.Sort],
    apply: @escaping (CatalogFilter.Listening, CatalogFilter.Sort) -> Void
  ) {
    _sort = State(initialValue: initial.sort)
    _progress = State(initialValue: initial.listening)
    self.options = options
    self.apply = apply
  }

  var body: some View {
    NavigationStack {
      Form {
        Picker("收听进度", selection: $progress) {
          ForEach(CatalogFilter.Listening.allCases, id: \.self) { Text($0.label).tag($0) }
        }.pickerStyle(.inline)
        Picker("排序", selection: $sort) {
          ForEach(options, id: \.self) { Text($0.label).tag($0) }
        }.pickerStyle(.inline)
      }
      .safeAreaInset(edge: .bottom) {
        Button("查看结果") {
          apply(progress, sort); dismiss()
        }
        .buttonStyle(PrimaryButtonStyle()).padding()
      }
      .readerPage("筛选与排序")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }.presentationDetents([.fraction(0.77), .large])
  }
}

struct CatalogViewport<Query: Equatable, Item: Decodable & Identifiable & Sendable, Content: View>: View {
  let store: CatalogPages<Query, Item>
  let query: Query
  let empty: String
  let load: @MainActor (PageMove) async -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 12) {
            Color.clear.frame(height: 0).id("top")
            if let problem = store.problem {
              StatusLine(problem) { Task { await load(.retry) } }
            } else if store.busy && store.items.isEmpty {
              ProgressView().padding(.vertical, 46)
            } else if store.loaded && store.items.isEmpty {
              ContentUnavailableView(empty, systemImage: "books.vertical")
            }
            content()
          }.padding(.horizontal, 18).padding(.bottom, 22)
        }
        .onChange(of: query) { proxy.scrollTo("top", anchor: .top) }
        .onChange(of: store.number) { proxy.scrollTo("top", anchor: .top) }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load(.refresh) }
      }
      if store.canGoBack || store.canGoForward {
        HStack {
          Button {
            Task { await load(.back) }
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "chevron.left"); Text("上一页")
            }.frame(minHeight: 44)
          }.disabled(!store.canGoBack)
          Spacer()
          if store.busy {
            ProgressView().controlSize(.small)
          } else {
            Text(store.total.map { "\(store.number) / \($0)" } ?? "第 \(store.number) 页")
              .foregroundStyle(Color.muted).monospacedDigit()
          }
          Spacer()
          Button {
            Task { await load(.forward) }
          } label: {
            HStack(spacing: 4) {
              Text("下一页"); Image(systemName: "chevron.right")
            }.frame(minHeight: 44)
          }.disabled(!store.canGoForward)
        }.font(.subheadline.weight(.medium)).disabled(store.busy).padding(.horizontal, 22)
      }
    }
    .task(id: query) { await load(.open) }
  }
}

struct BookResults: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  let books: [BookSummary]
  let grid: Bool
  var search: LibrarySearch?

  var body: some View {
    if grid {
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 145 : 98, maximum: 190), spacing: 15)],
        alignment: .leading,
        spacing: 20
      ) {
        ForEach(books) { book in
          BookTile(book: book, search: search)
            .frame(maxHeight: .infinity, alignment: .top)
        }
      }
    } else {
      ForEach(books) { book in
        let playable = reader.rules.webPlayback && book.availability == "available" && book.card?.hasAudio != false
        BookRow(
          item: book.id,
          title: book.title,
          subtitle: subtitle(book),
          cover: book.cover,
          time: book.card?.progressMs,
          duration: book.durationMs,
          playable: playable,
          card: AlbumPreview(book),
          search: search
        )
        .contextMenu { BookActions(book: book) }
      }
    }
  }

  private func subtitle(_ book: BookSummary) -> String {
    var text = [book.author]
    if let volume = book.card?.seriesVolume { text.insert("第 \(volume) 卷", at: 0) }
    if book.card?.completed == true { text.append("已听完") }
    if book.availability != "available" { text.append("暂不可用") }
    return text.joined(separator: " · ")
  }
}
