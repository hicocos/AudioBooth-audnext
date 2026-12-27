import SwiftUI

struct CollectionsList: View {
  @Environment(ReaderContext.self) private var reader
  @State private var lists: [BookCollection] = []
  @State private var creating = false
  @State private var problem: String?
  @State private var loading = true

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 10) {
        Button {
          creating = true
        } label: {
          Label("新建书单", systemImage: "plus")
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.foam, in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.vertical, 8)
        if let problem { StatusLine(problem) { Task { await load() } } }
        if loading && lists.isEmpty { ProgressView().padding(.top, 40) }
        if !loading && problem == nil && lists.isEmpty {
          ContentUnavailableView(
            "还没有书单",
            systemImage: "text.badge.plus",
            description: Text("新建书单后，可以从专辑详情添加喜欢的内容。")
          )
        }
        ForEach(lists) { list in
          NavigationLink(value: ReaderRoute.collection(list.id)) {
            HStack(spacing: 15) {
              if let first = list.items.first {
                BookArtwork(cover: first.preview?.cover, title: first.title, radius: 10)
                  .frame(width: 60, height: 68)
                  .background(Color.foam, in: RoundedRectangle(cornerRadius: 10).offset(x: 4, y: -3))
              } else {
                Image(systemName: "text.book.closed")
                  .font(.title2).frame(width: 60, height: 68).background(
                    Color.mist,
                    in: RoundedRectangle(cornerRadius: 10)
                  )
              }
              VStack(alignment: .leading, spacing: 7) {
                Text(list.title).foregroundStyle(Color.ink).font(.headline).lineLimit(2)
                Text("\(list.items.count) 项").font(.subheadline).foregroundStyle(Color.muted)
              }
              Spacer()
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
            }
            .contentShape(Rectangle()).padding(.vertical, 6)
          }.buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 20)
    }
    .task(id: reader.library.collectionsChanged) { await load() }
    .refreshable { await load() }
    .sheet(isPresented: $creating) { AddToCollection(members: []) }
  }

  private func load() async {
    loading = true
    defer { loading = false }
    do {
      lists = try await reader.api.collections(tracks: reader.rules.collectionTracks == true)
      problem = nil
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }
}

struct AddToCollection: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let members: [CollectionMember]
  @State private var name = ""
  @State private var lists: [BookCollection] = []
  @State private var problem: String?
  @State private var busy = false

  var body: some View {
    NavigationStack {
      List {
        if let problem {
          StatusLine(problem) { Task { await load() } }.listRowInsets(EdgeInsets())
        }
        Section("新建书单") {
          TextField("书单名称", text: $name)
          Button {
            Task { await add(to: nil) }
          } label: {
            Label(members.isEmpty ? "创建" : "创建并加入", systemImage: "plus")
          }
          .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if !members.isEmpty && !lists.isEmpty {
          Section("已有书单") {
            ForEach(lists) { list in
              let included = additions(to: list).isEmpty
              Button {
                Task { await add(to: list) }
              } label: {
                HStack {
                  Text(list.title).foregroundStyle(Color.ink)
                  Spacer()
                  if included {
                    Image(systemName: "checkmark").accessibilityLabel("已加入")
                  } else {
                    Text("\(list.items.count) 项").font(.caption).foregroundStyle(Color.muted)
                  }
                }
              }.disabled(included)
            }
          }
        }
      }
      .disabled(busy)
      .overlay { if busy { ProgressView() } }
      .scrollContentBackground(.hidden)
      .readerPage(members.isEmpty ? "新建书单" : "加入书单")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      }
      .task { if !members.isEmpty { await load() } }
    }
    .presentationDetents([.medium, .large])
    .interactiveDismissDisabled(busy)
  }

  private func additions(to list: BookCollection?) -> [CollectionMember] {
    var existing = Set<CollectionMember>()
    for entry in list?.items ?? [] {
      existing.insert(entry.id)
      if let track = entry.track { existing.insert(CollectionMember(entry.itemId, track: track.id)) }
    }
    return members.filter { existing.insert($0).inserted }
  }

  private func add(to list: BookCollection?) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await reader.api.editCollection(
        list,
        title: list?.title ?? name,
        tracks: reader.rules.collectionTracks == true,
        adding: additions(to: list)
      )
      reader.library.collectionsChanged += 1
      reader.message = members.isEmpty ? "书单已创建。" : "已加入书单。"
      dismiss()
    } catch {
      if (error as? ReaderError)?.code == "REVISION_MISMATCH" { await load() }
      problem = ReaderError.message(error)
    }
  }

  private func load() async {
    do {
      lists = try await reader.api.collections(tracks: reader.rules.collectionTracks == true)
      problem = nil
    } catch { problem = ReaderError.message(error) }
  }
}
