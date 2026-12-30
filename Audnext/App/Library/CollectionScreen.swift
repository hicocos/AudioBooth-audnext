import SwiftUI

struct CollectionScreen: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let id: ReaderID
  @State private var list: BookCollection?
  @State private var playback: CollectionPlayback?
  @State private var loadID = ReaderID()
  @State private var problem: String?
  @State private var busy = false
  @State private var name = ""
  @State private var renaming = false
  @State private var deleting = false
  @State private var adding = false
  @State private var showing = Set<CollectionGroup.Key>()
  @State private var offline = false
  @State private var revealFirst = false
  @State private var pendingOrder: [CollectionGroup]?
  private var changing: Bool { busy || pendingOrder != nil }

  var body: some View {
    ScrollViewReader { scroll in
      contents
        .onChange(of: pendingOrder?.first?.id ?? playback?.groups.first?.id) { _, first in
          guard revealFirst, first != nil else { return }
          revealFirst = false
          scroll.scrollTo("collection-summary", anchor: .top)
        }
    }
  }

  private var contents: some View {
    List {
      if let problem { StatusLine(problem) { Task { await load() } } }
      if let list, let playback {
        let groups = pendingOrder ?? playback.groups
        if offline { Text("仅显示本机可收听的内容").font(.footnote).foregroundStyle(Color.muted) }
        if !list.items.isEmpty {
          HStack {
            Text("共 \(list.items.count) 项").font(.subheadline).foregroundStyle(Color.muted)
            if pendingOrder != nil { ProgressView().accessibilityLabel("正在保存顺序") }
            Spacer()
            if reader.player.current != nil && reader.player.resumeChoice == nil && !playback.requests.isEmpty
              && reader.rules.webPlayback
            {
              Menu("加入连播") { QueueActions(entries: { playback.requests }) }
            }
            Button("顺序播放", systemImage: "play.fill") {
              if let first = groups.first?.entries.first { play(from: first) }
            }
            .disabled(!reader.rules.webPlayback || playback.requests.isEmpty)
          }.listRowBackground(Color.clear).id("collection-summary")
          ForEach(groups) { group in
            album(group).id(group.id)
          }
          .onMove { offsets, destination in
            reorder(list, offsets: offsets, destination: destination)
          }.moveDisabled(offline || !reader.online || changing)
        } else {
          ContentUnavailableView("书单里还没有内容", systemImage: "text.badge.plus", description: Text("点右上角的加号，选择整本专辑或单集。"))
            .listRowBackground(Color.clear)
        }
      } else if problem == nil {
        ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
      }
    }
    .disabled(changing)
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .readerPage(list?.title ?? "书单")
    .toolbar {
      if reader.online && !offline {
        ToolbarItem(placement: .topBarTrailing) {
          Button("加入专辑", systemImage: "plus") { adding = true }.disabled(changing || list == nil)
        }
        ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(changing || list == nil) }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("重命名", systemImage: "pencil") {
              name = list?.title ?? ""; renaming = true
            }
            Button("删除书单", systemImage: "trash", role: .destructive) { deleting = true }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .disabled(changing || list == nil).accessibilityLabel("管理书单")
        }
      }
    }
    .sheet(isPresented: $adding) { if let list { CollectionAlbumPicker(destination: list) } }
    .task(id: "\(reader.library.collectionsChanged)-\(reader.online)") { await load() }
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

  @ViewBuilder
  private func album(_ group: CollectionGroup) -> some View {
    if let first = group.entries.first {
      if group.id.episodes {
        DisclosureGroup(
          isExpanded: Binding(
            get: { showing.contains(group.id) },
            set: { value in
              if value { showing.insert(group.id) } else { showing.remove(group.id) }
            }
          )
        ) {
          ForEach(group.entries) { entry in
            HStack(spacing: 10) {
              Button {
                play(from: entry)
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text(entry.track?.title ?? "已失效的音频").font(.subheadline).lineLimit(2)
                  Text(entry.playable ? ListeningTime.duration(entry.track?.durationMs) : "已失效，连播时跳过")
                    .font(.caption).foregroundStyle(Color.muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
              }.buttonStyle(.borderless).disabled(!reader.rules.webPlayback || !entry.playable)
              if reader.online && !offline {
                Menu {
                  Button("从书单移除本集", systemImage: "minus.circle", role: .destructive) { edit(removing: [entry.id]) }
                } label: {
                  Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }.accessibilityLabel("单集操作")
              }
            }
          }
        } label: {
          HStack(spacing: 11) {
            BookArtwork(cover: first.preview?.cover, title: first.title, radius: 9).frame(width: 48, height: 58)
            VStack(alignment: .leading, spacing: 5) {
              Text(group.title).font(.subheadline.bold()).lineLimit(2)
              Text("已选 \(group.entries.count) 集").font(.caption).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 0)
            if reader.rules.webPlayback && group.entries.contains(where: \.playable) {
              SymbolButton("从这组开始播放", "play.fill") { play(from: first) }.buttonStyle(.borderless)
            }
          }
        }.swipeActions {
          if reader.online && !offline {
            Button("移除整组", role: .destructive) { edit(removing: group.entries.map(\.id)) }
          }
        }
      } else {
        row(first).swipeActions {
          if reader.online && !offline { Button("移除", role: .destructive) { edit(removing: [first.id]) } }
        }
      }
    }
  }

  private func row(_ item: CollectionEntry) -> some View {
    HStack {
      NavigationLink(
        value: ReaderRoute.book(
          item.itemId,
          version: offline ? item.mediaVersionId : nil,
          preview:
            AlbumPreview(
              id: item.itemId,
              title: item.title,
              version: item.mediaVersionId,
              cover: item.preview?.cover,
              duration: item.preview?.durationMs
            )
        )
      ) {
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
    guard let playback, let index = playback.index(for: item.id) else { return }
    let items = playback.requests
    let card = AlbumPreview(
      id: item.itemId,
      title: item.title,
      version: item.mediaVersionId,
      cover: item.preview?.cover,
      duration: item.preview?.durationMs
    )
    reader.play(
      items[index],
      then: Array(items.dropFirst(index + 1)),
      precededBy: Array(items.prefix(index)),
      preview: card
    )
  }

  private func load() async {
    let token = ReaderID()
    loadID = token
    defer {
      if loadID == token {
        pendingOrder = nil
        revealFirst = false
      }
    }
    do {
      let online = reader.online
      let values = try await reader.lists.load(online: online, tracks: reader.rules.collectionTracks == true)
      let match = values.first { $0.id == id }
      var plan: CollectionPlayback?
      if let match { plan = try await CollectionPlayback.prepare(match, offline: !online) }
      try Task.checkCancellation()
      guard loadID == token, reader.online == online else { return }
      offline = !online
      list = match
      playback = plan
      problem = list == nil ? "找不到这份书单。" : nil
    } catch {
      if !Task.isCancelled, loadID == token {
        if (error as? ReaderError)?.removesPreview == true { list = nil; playback = nil }
        problem = ReaderError.message(error)
      }
    }
  }

  private func reorder(_ source: BookCollection, offsets: IndexSet, destination: Int) {
    guard !changing, !offline, reader.online, list?.revision == source.revision,
      let original = playback?.groups, !offsets.isEmpty, offsets.allSatisfy(original.indices.contains),
      (0...original.count).contains(destination)
    else { return }
    var order = original
    order.move(fromOffsets: offsets, toOffset: destination)
    guard order.map(\.id) != original.map(\.id) else { return }
    revealFirst = order.first?.id != original.first?.id
    pendingOrder = order
    busy = true
    loadID = ReaderID()
    problem = nil
    Task {
      defer { busy = false }
      do {
        guard
          try await reader.api.reorderCollection(
            source,
            moving: offsets,
            to: destination,
            tracks: reader.rules.collectionTracks == true,
            groupMoves: reader.rules.collectionGroupMoves == true
          )
        else { pendingOrder = nil; return }
        guard reader.active else { pendingOrder = nil; return }
        reader.library.collectionsChanged += 1
      } catch {
        await load()
        problem = ReaderError.message(error)
      }
    }
  }

  private func edit(title: String? = nil, removing: [CollectionMember] = [], adding: [CollectionMember] = []) {
    guard reader.online, !offline, let list, !changing else { return }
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
    guard reader.online, !offline, let list, !changing else { return }
    busy = true
    defer { busy = false }
    do {
      try await reader.api.deleteCollection(list, tracks: reader.rules.collectionTracks == true)
      reader.lists.forget(id)
      dismiss()
      reader.library.collectionsChanged += 1
    } catch {
      await load()
      problem = ReaderError.message(error)
    }
  }
}
