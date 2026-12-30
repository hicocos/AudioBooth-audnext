import SwiftUI

struct LibraryPicker: View {
  @Environment(ReaderContext.self) private var reader
  var compact = false

  var body: some View {
    @Bindable var library = reader.library
    if library.canSwitchLibrary {
      Menu {
        Picker("选择书库", selection: $library.selectedLibrary) {
          Text("全部书库").tag(ReaderID?.none)
          ForEach(library.libraries) { shelf in
            Text(shelf.name).tag(Optional(shelf.id))
          }
        }
        if library.librariesError != nil { retry }
      } label: {
        label(library.libraryName, menu: true)
      }
    } else if library.librariesError != nil {
      retry
    } else if !library.libraries.isEmpty {
      label(library.libraryName, menu: false)
    }
  }

  private var retry: some View {
    Button("重新获取书库", systemImage: "arrow.clockwise") { Task { await reader.library.reloadLibraries() } }
  }

  private func label(_ name: String, menu: Bool) -> some View {
    HStack(spacing: 4) {
      Text(name).lineLimit(1).truncationMode(.tail)
      if menu { Image(systemName: "chevron.down").font(.caption2.bold()) }
    }
    .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
    .frame(minHeight: compact ? 18 : 40)
    .contentShape(Rectangle())
    .accessibilityLabel(menu ? "切换书库，当前为\(name)" : "当前书库，\(name)")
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
      StatusLine(text) { Task { await load(store.retryMore) } }
    } else if store.loaded && store.items.isEmpty && store.nextCursor == nil {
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

extension ContinuingBook {
  var card: AlbumPreview {
    AlbumPreview(
      id: id,
      title: title,
      version: position.mediaVersionId,
      cover: preview?.cover,
      duration: preview?.durationMs,
      position: position.bookMs
    )
  }
}

struct ContinuingRow: View {
  @Environment(ReaderContext.self) private var reader
  @State private var removing: ContinuingBook?
  @State private var busy = false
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
      playable: playable,
      card: book.card
    )
    .contextMenu {
      if reader.online {
        Button("从最近在听移除", systemImage: "eye.slash") { removing = book }.disabled(busy)
      }
    }
    .confirmationDialog(
      "从最近在听移除？",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible,
      presenting: removing
    ) { entry in
      Button("移除", role: .destructive) { Task { await remove(entry) } }
    } message: { entry in
      Text("只从账号的最近在听列表移除《\(entry.title)》。续听位置、书签、统计和本机记录都会保留。")
    }
  }

  private func remove(_ entry: ContinuingBook) async {
    guard !busy, reader.active, reader.online else { return }
    busy = true
    defer { busy = false }
    do {
      try await reader.api.hideRecent(entry)
      reader.message = "已从最近在听移除。"
    } catch { reader.message = ReaderError.message(error) }
    if reader.active { await reader.library.reloadHome(force: true) }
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
    .task(id: library.selectedLibrary) { await library.reloadHome() }
    .refreshable { await library.loadRecent() }
  }
}
