import SwiftUI

struct LibraryPicker: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    @Bindable var library = reader.library
    Menu {
      Picker("选择书库", selection: $library.selectedLibrary) {
        Text("全部书库").tag(ReaderID?.none)
        ForEach(library.libraries) { shelf in
          Text(shelf.name).tag(Optional(shelf.id))
        }
      }
      if library.librariesError != nil {
        Button("重新获取书库", systemImage: "arrow.clockwise") { Task { await library.reloadLibraries() } }
      }
    } label: {
      HStack(spacing: 5) {
        Text(library.libraryName).lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2.bold())
      }
      .font(.subheadline.weight(.medium))
      .frame(minHeight: 40)
    }
  }
}

struct SearchLink: View {
  var body: some View {
    NavigationLink(value: ReaderRoute.search) {
      Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44)
    }.accessibilityLabel("搜索")
  }
}

struct SectionTitle: View {
  let title: String
  var route: ReaderRoute?

  init(_ title: String, route: ReaderRoute? = nil) {
    self.title = title
    self.route = route
  }

  var body: some View {
    HStack {
      Text(title).font(.title3.bold()).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
      Spacer()
      if let route {
        NavigationLink(value: route) {
          HStack(spacing: 5) {
            Text("全部")
            Image(systemName: "chevron.right").font(.caption.weight(.medium))
          }
          .font(.subheadline.weight(.medium)).frame(minHeight: 38)
        }
        .accessibilityLabel("查看全部\(title)")
      }
    }
  }
}

struct PageFooter<Item: Decodable & Identifiable & Sendable>: View {
  let store: PageStore<Item>
  let empty: String
  let load: (Bool) async -> Void

  var body: some View {
    if store.loading {
      ProgressView().padding(24).frame(maxWidth: .infinity)
    } else if let text = store.problem {
      StatusLine(text) { Task { await load(!store.items.isEmpty && store.nextCursor != nil) } }
    } else if store.loaded && store.items.isEmpty {
      ContentUnavailableView(empty, systemImage: "books.vertical")
        .foregroundStyle(Color.muted).padding(.vertical, 30)
    } else if store.nextCursor != nil {
      Button {
        Task { await load(true) }
      } label: {
        Label("加载更多", systemImage: "chevron.down").font(.subheadline.weight(.medium))
          .frame(maxWidth: .infinity, minHeight: 48)
      }
    }
  }
}

struct ContinuingRow: View {
  @Environment(ReaderContext.self) private var reader
  let book: ContinuingBook

  var body: some View {
    let playable = reader.rules.webPlayback && book.preview?.playable != false
    BookRow(
      item: book.id,
      title: book.title,
      subtitle: "已听到 \(ListeningTime.clock(book.position.bookMs))",
      cover: book.preview?.cover,
      time: book.position.bookMs,
      duration: book.preview?.durationMs,
      playable: playable
    )
  }
}

struct ContinuingScreen: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    let library = reader.library
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 6) {
        LibraryPicker()
        ForEach(library.listening.items) { book in ContinuingRow(book: book) }
        PageFooter(store: library.listening, empty: "还没有在听的书") { more in
          await library.loadRecent(more: more)
        }
      }.padding(.horizontal, 20).padding(.bottom, 20)
    }
    .readerPage("在听")
    .task(id: library.selectedLibrary) { await library.loadRecent(reset: true) }
    .refreshable { await library.loadRecent() }
  }
}
