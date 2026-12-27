import SwiftUI

struct CollectionAlbumPicker: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let destination: BookCollection
  @State private var store = CatalogPages<CatalogFilter, BookSummary>()
  @State private var query = CatalogFilter()
  @State private var text = ""
  @State private var selected: BookDetail?
  @State private var fetching: ReaderID?
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      VStack(spacing: 4) {
        if let problem { StatusLine(problem).padding(.horizontal) }
        CatalogViewport(store: store, query: query, empty: "没有找到相关专辑", load: load) {
          ForEach(store.items) { item in
            Button {
              Task { await show(item.id) }
            } label: {
              HStack(spacing: 12) {
                BookArtwork(cover: item.cover, title: item.title).frame(width: 54, height: 63)
                VStack(alignment: .leading, spacing: 5) {
                  Text(item.title).font(.headline).lineLimit(2)
                  Text(item.author).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                }.multilineTextAlignment(.leading)
                Spacer()
                if fetching == item.id {
                  ProgressView()
                } else {
                  Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
                }
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(fetching != nil)
          }
        }
      }.readerPage("选择专辑")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索书名、作者或演播者")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .topBarTrailing) { LibraryPicker() }
        }
        .onChange(of: reader.library.selectedLibrary, initial: true) { _, value in query.library = value }
        .task(id: text) {
          if !text.isEmpty { do { try await Task.sleep(for: .milliseconds(280)) } catch { return } }
          let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
          query.text = term
          query.sort = term.isEmpty ? .title : .relevance
        }
        .sheet(item: $selected) { detail in
          if let timeline = detail.timeline {
            TrackPicker(book: detail, timeline: timeline, destination: destination, completed: { dismiss() })
          }
        }
    }
  }

  private func load(_ move: PageMove) async {
    let term = query
    await store.load(term, move: move) { cursor, numbered in
      try await reader.api.books(term, cursor: cursor, numbered: numbered)
    }
  }

  private func show(_ item: ReaderID) async {
    guard fetching == nil else { return }
    fetching = item
    problem = nil
    defer { fetching = nil }
    do {
      let detail = try await reader.api.book(item)
      guard detail.timeline != nil else { throw ReaderError.explanation("当前专辑还没有可选音频。") }
      selected = detail
    } catch { problem = ReaderError.message(error) }
  }
}
