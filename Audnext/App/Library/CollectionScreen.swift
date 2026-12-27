import SwiftUI

struct CollectionScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let id: ReaderID
  @State private var list: BookCollection?
  @State private var problem: String?
  @State private var busy = false
  @State private var name = ""
  @State private var renaming = false
  @State private var deleting = false

  var body: some View {
    List {
      if let problem { StatusLine(problem) { Task { await load() } } }
      if let list {
        if !list.items.isEmpty {
          HStack {
            Text("共 \(list.items.count) 项").font(.subheadline).foregroundStyle(Color.muted)
            Spacer()
            Button("顺序播放", systemImage: "play.fill") { play(from: list.items[0]) }
              .disabled(!reader.rules.webPlayback || !list.items.contains(where: \.playable))
          }.listRowBackground(Color.clear)
          ForEach(list.items) { item in
            row(item)
              .swipeActions {
                Button("移除", role: .destructive) { edit(removing: [item.id]) }
              }
          }
          .onMove { offsets, destination in
            var next = list.items.map(\.id)
            next.move(fromOffsets: offsets, toOffset: destination)
            edit(removing: list.items.map(\.id), adding: next)
          }
        } else {
          ContentUnavailableView("书单里还没有内容", systemImage: "text.badge.plus", description: Text("在专辑详情中选择“加入书单”。"))
            .listRowBackground(Color.clear)
        }
      } else if problem == nil {
        ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
      }
    }
    .disabled(busy)
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .readerPage(list?.title ?? "书单")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(busy || list == nil) }
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("重命名", systemImage: "pencil") {
            name = list?.title ?? ""; renaming = true
          }
          Button("删除书单", systemImage: "trash", role: .destructive) { deleting = true }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .disabled(busy || list == nil).accessibilityLabel("管理书单")
      }
    }
    .task(id: reader.library.collectionsChanged) { await load() }
    .refreshable { await load() }
    .alert("重命名书单", isPresented: $renaming) {
      TextField("书单名称", text: $name)
      Button("保存") { edit(title: name) }
      Button("取消", role: .cancel) {}
    }
    .confirmationDialog("删除这份书单？", isPresented: $deleting, titleVisibility: .visible) {
      Button("删除书单", role: .destructive) { Task { await remove() } }
    } message: {
      Text("书单会从所有设备移除，专辑和个人收藏会保留。")
    }
  }

  private func row(_ item: CollectionEntry) -> some View {
    HStack {
      NavigationLink(value: ReaderRoute.book(item.itemId)) {
        HStack(spacing: 12) {
          BookArtwork(cover: item.preview?.cover, title: item.title, radius: 8).frame(width: 47, height: 55)
          VStack(alignment: .leading, spacing: 5) {
            Text(item.track?.title ?? item.title).font(.subheadline.bold()).lineLimit(2)
            Text(item.track == nil ? "整本" : item.title).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
            if !item.playable { Text("暂不可播").font(.caption2).foregroundStyle(Color.rust) }
          }
        }
      }
      if item.playable && reader.rules.webPlayback {
        SymbolButton("从这里开始播放", "play.fill") { play(from: item) }
          .buttonStyle(.borderless)
      }
    }.padding(.vertical, 4)
  }

  private func play(from item: CollectionEntry) {
    guard let items = list?.items, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
    let requests = items[index...].filter(\.playable).map {
      PlayRequest($0.itemId, title: $0.title, selection: $0.selection)
    }
    if let first = requests.first { reader.play(first, then: Array(requests.dropFirst())) }
  }

  private func load() async {
    do {
      let values = try await reader.api.collections(tracks: reader.rules.collectionTracks == true)
      try Task.checkCancellation()
      list = values.first { $0.id == id }
      problem = list == nil ? "找不到这份书单。" : nil
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }

  private func edit(title: String? = nil, removing: [CollectionMember] = [], adding: [CollectionMember] = []) {
    guard let list, !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await reader.api.editCollection(
          list,
          title: title ?? list.title,
          tracks: reader.rules.collectionTracks == true,
          removing: removing,
          adding: adding
        )
        reader.library.collectionsChanged += 1
      } catch {
        await load()
        problem = ReaderError.message(error)
      }
    }
  }

  private func remove() async {
    guard let list, !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await reader.api.deleteCollection(list, tracks: reader.rules.collectionTracks == true)
      dismiss()
      reader.library.collectionsChanged += 1
    } catch {
      await load()
      problem = ReaderError.message(error)
    }
  }
}
