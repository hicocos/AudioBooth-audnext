import SwiftUI

struct BookmarkSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let book: BookDetail
  var capture: Position?
  var embedded = false
  var refresh = 0
  var albumPosition: Int64?
  @State private var store = PageStore<Bookmark>()
  @State private var draft: BookmarkDraft?
  @State private var deleting: Bookmark?
  @State private var problem: String?
  @State private var didCapture = false

  private struct Revision: Hashable {
    let changes: Int
    let reload: Int
    let online: Bool
  }

  var body: some View {
    let revision = Revision(changes: reader.bookmarks.revision, reload: refresh, online: reader.online)
    Group {
      if embedded {
        LazyVStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("书签与笔记").font(.headline)
            Spacer()
            addButton
          }.frame(minHeight: 44)
          entries
        }
      } else {
        NavigationStack {
          List { entries }
            .listStyle(.plain)
            .readerPage("书签与笔记")
            .refreshable { await load(false) }
            .toolbar {
              ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
              ToolbarItem(placement: .topBarTrailing) { addButton }
            }
        }
      }
    }
    .task(id: revision) {
      if let capture, !didCapture {
        didCapture = true
        edit(nil, point: capture)
      }
      await load(false)
    }
    .sheet(item: $draft) { item in
      BookmarkEditor(book: book, draft: item) { Task { await load(false) } }
    }
    .confirmationDialog(
      "删除这条书签？",
      isPresented: Binding(
        get: { deleting != nil },
        set: { if !$0 { deleting = nil } }
      ),
      titleVisibility: .visible,
      presenting: deleting
    ) { mark in
      Button("删除", role: .destructive) { Task { await remove(mark) } }
    }
  }

  private var waitingForPosition: Bool {
    reader.player.current?.itemId == book.id && (reader.player.awaitingPosition || reader.player.resumeChoice != nil)
  }

  private var addButton: some View {
    Button {
      Task { await makeBookmark() }
    } label: {
      Label("添加书签", systemImage: "bookmark.fill")
        .font(.subheadline.weight(.medium)).frame(minHeight: 42)
    }
    .disabled(book.timeline == nil || waitingForPosition)
  }

  @ViewBuilder
  private var entries: some View {
    if let problem { StatusLine(problem) }
    let pending = reader.bookmarks.pending.filter { $0.item == book.id }
    if !pending.isEmpty {
      Section("待同步") {
        ForEach(pending) { entry in
          PendingNoteRow(note: entry, book: book, dismissOnPlay: !embedded)
        }
      }
    }
    ForEach(store.items) { mark in
      bookmark(mark)
        .swipeActions {
          if reader.online && !embedded {
            Button("删除", role: .destructive) { deleting = mark }
            Button("编辑") { edit(mark) }.tint(Color.forest)
          }
        }
    }
    if !store.items.isEmpty || pending.isEmpty {
      PageFooter(store: store, empty: reader.online ? "还没有书签" : "还没有保存在本机的书签") { more in await load(more) }
        .listRowSeparator(.hidden)
    }
  }

  private func bookmark(_ mark: Bookmark) -> some View {
    let current = book.timeline?.contains(mark.position) == true
    let available = reader.online || reader.downloads.hasPosition(mark.position, item: book.id)
    let label = !current ? "旧版本位置" : !available ? "本机未下载" : book.timeline?.chapter(at: mark.position.bookMs)?.title
    return HStack(spacing: 10) {
      Button {
        if !embedded { dismiss() }
        reader.play(
          PlayRequest(
            book.id,
            title: book.title,
            position: mark.position,
            download: reader.online ? nil : mark.position.mediaVersionId
          ),
          preview: AlbumPreview(book)
        )
      } label: {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Label(ListeningTime.clock(mark.position.bookMs), systemImage: "bookmark.fill")
              .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Color.forest)
            Text(label ?? "整书").lineLimit(1).font(.caption).foregroundStyle(Color.muted)
          }
          Text(mark.note).lineLimit(4).font(.body).foregroundStyle(Color.ink)
          Text(mark.updatedAt, format: .dateTime.month().day().hour().minute())
            .font(.caption2).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(!current || !available || !book.canPlay || !reader.rules.webPlayback)
      Menu {
        Button("编辑笔记", systemImage: "pencil") { edit(mark) }
        Button("删除", systemImage: "trash", role: .destructive) { deleting = mark }
      } label: {
        Image(systemName: "ellipsis").frame(width: 44, height: 44)
      }.accessibilityLabel("管理书签").disabled(!reader.online)
    }
    .padding(.vertical, 7)
  }

  private func load(_ more: Bool) async {
    guard reader.online else {
      reader.journal.loadNotes(for: book.id)
      let cached =
        reader.journal.notes[book.id]?.map(\.mark) ?? book.mediaVersionId.map(reader.downloads.storedBookmarks) ?? []
      await store.load(reset: true) { _ in Page(items: cached, nextCursor: nil) }
      return
    }
    reader.bookmarks.retry()
    let updated = await store.load(more: more) { cursor in try await reader.api.bookmarks(for: book.id, cursor: cursor)
    }
    if updated, reader.active, reader.online, let version = book.mediaVersionId {
      reader.journal.index(
        store.items,
        item: book.id,
        title: book.title,
        timeline: book.timeline,
        complete: store.nextCursor == nil
      )
      reader.downloads.cacheBookmarks(store.items, for: version, complete: store.nextCursor == nil)
    }
  }

  private func makeBookmark() async {
    guard !waitingForPosition, let timeline = book.timeline else { return }
    if reader.player.tracksPosition(in: book) {
      edit(nil, point: timeline.position(at: reader.player.displayedMs))
    } else if !reader.online {
      guard let local = reader.downloads.books[timeline.mediaVersionId], reader.downloads.allowed, local.valid else {
        problem = "此专辑没有可用的离线许可。"
        return
      }
      let point = reader.downloads.positions[local.id]?.position ?? timeline.position(at: albumPosition ?? 0)
      if reader.downloads.hasPosition(point, item: book.id) {
        edit(nil, point: point)
      } else if let first = try? local.selectedResume(nil) {
        edit(nil, point: first)
      } else {
        problem = "请先选择本机已下载的单集。"
      }
    } else if let albumPosition {
      edit(nil, point: timeline.position(at: albumPosition))
    } else {
      do {
        let saved = try await reader.api.progress(book.id)
        let point = saved.position.flatMap { timeline.contains($0) ? $0 : nil } ?? timeline.position(at: 0)
        edit(nil, point: point)
      } catch { problem = ReaderError.message(error) }
    }
  }

  private func edit(_ original: Bookmark?, point: Position? = nil) {
    guard let position = original?.position ?? point else { return }
    let label = book.timeline?.chapter(at: position.bookMs)?.title ?? book.title
    draft = BookmarkDraft(original: original, position: position, note: original?.note ?? label)
  }

  private func remove(_ mark: Bookmark) async {
    do {
      try await reader.api.deleteBookmark(mark)
      reader.journal.removeMark(mark)
      let version = mark.position.mediaVersionId
      let remaining = reader.downloads.storedBookmarks(version).filter { $0.id != mark.id }
      reader.downloads.cacheBookmarks(remaining, for: version)
      problem = nil
    } catch { problem = ReaderError.message(error) }
    await load(false)
  }
}

struct BookmarkEditor: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let book: BookDetail
  let draft: BookmarkDraft
  let saved: @MainActor () -> Void
  private enum Change {
    case updated(Bookmark)
    case removed
    case unavailable
  }
  @State private var original: Bookmark?
  @State private var change: Change?
  @State private var text: String
  @State private var discard = false
  private var edited: Bool { !text.utf8.elementsEqual(draft.note.utf8) }
  @State private var busy = false
  @State private var problem: String?

  init(book: BookDetail, draft: BookmarkDraft, saved: @escaping @MainActor () -> Void) {
    self.book = book
    self.draft = draft
    self.saved = saved
    _original = State(initialValue: draft.original)
    _text = State(initialValue: draft.note)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(book.title).font(.headline).lineLimit(2)
          Label(ListeningTime.clock(original?.position.bookMs ?? draft.position.bookMs), systemImage: "bookmark")
            .font(.subheadline.monospacedDigit())
          TextField("写下此刻的想法", text: $text, axis: .vertical).lineLimit(3...9)
        } footer: {
          VStack(alignment: .leading, spacing: 4) {
            Text("\(text.unicodeScalars.count) / 2048")
            Text(reader.online ? "保存后，笔记会同步到当前站点。" : "新书签先保存在本机，联网后再同步。")
          }
        }
        if let change { review(change) }
        if let problem { StatusLine(problem) }
      }
      .disabled(busy)
      .navigationTitle(original == nil ? "添加书签" : "编辑笔记")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") {
            if edited { discard = true } else { dismiss() }
          }.disabled(busy)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { Task { await save() } }
            .disabled(
              busy || change != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || text.unicodeScalars.count > 2048
            )
        }
      }
    }
    .presentationDetents([.medium, .large])
    .interactiveDismissDisabled(busy || edited)
    .confirmationDialog("放弃未保存的笔记？", isPresented: $discard, titleVisibility: .visible) {
      Button("放弃修改", role: .destructive) { dismiss() }
      Button("继续编辑", role: .cancel) {}
    }
  }

  @ViewBuilder
  private func review(_ state: Change) -> some View {
    switch state {
    case .updated(let mark):
      Section("另一台设备已修改笔记") {
        Text(mark.note).textSelection(.enabled)
        Button("使用站点内容") {
          original = mark
          text = mark.note
          change = nil
        }
        Button("保留我的输入，继续编辑") {
          original = mark
          change = nil
        }
      }
    case .removed:
      Section("原书签已被移除") {
        Button("将我的输入另存为新书签") {
          original = nil
          change = nil
        }
        .disabled(book.timeline?.contains(draft.position) != true)
      }
    case .unavailable:
      Button("重新读取站点版本") {
        Task {
          busy = true
          await reloadVersion()
          busy = false
        }
      }
    }
  }

  private func reloadVersion() async {
    guard let original else { return }
    do {
      let snapshot = try await reader.api.bookmarkSnapshot(for: book.id)
      reader.journal.index(snapshot, item: book.id, title: book.title, timeline: book.timeline, complete: true)
      if let version = book.mediaVersionId { reader.downloads.cacheBookmarks(snapshot, for: version) }
      problem = nil
      saved()
      if let current = snapshot.first(where: { $0.id == original.id }) {
        if current.note == text.trimmingCharacters(in: .whitespacesAndNewlines) {
          dismiss()
        } else {
          change = .updated(current)
        }
      } else {
        change = .removed
      }
    } catch {
      change = .unavailable
      problem = ReaderError.message(error)
    }
  }

  private func save() async {
    guard !busy, change == nil else { return }
    busy = true
    defer { busy = false }
    do {
      if let original {
        let mark = try await reader.api.saveBookmark(original, item: book.id, position: original.position, note: text)
        reader.journal.index([mark], item: book.id, title: book.title, timeline: book.timeline, complete: false)
        reader.downloads.cacheBookmarks([mark], for: mark.position.mediaVersionId, complete: false)
        saved()
      } else {
        let confirmed = try await reader.bookmarks.create(book: book, point: draft.position, note: text)
        if !confirmed { reader.message = "书签已保存到本机，等待同步。" }
      }
      dismiss()
    } catch {
      if let failure = error as? ReaderError, original != nil {
        switch failure {
        case .server(409, "REVISION_MISMATCH", _), .server(404, _, _):
          await reloadVersion()
          return
        default: break
        }
      }
      problem = ReaderError.message(error)
    }
  }
}

struct PendingNoteRow: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let note: PendingNote
  var book: BookDetail? = nil
  var dismissOnPlay = true
  @State private var discarding = false

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Label(note.title + " · " + ListeningTime.clock(note.point.bookMs), systemImage: "bookmark")
        .font(.caption.bold()).foregroundStyle(Color.forest)
      if let chapter = note.chapter, chapter != note.text { Text(chapter).font(.caption).foregroundStyle(Color.muted) }
      Text(note.text).textSelection(.enabled)
      if let book, book.id == note.item, reader.rules.webPlayback, book.canPlay,
        book.timeline?.contains(note.point) == true
      {
        let available = reader.downloads.hasPosition(note.point, item: note.item)
        Button(reader.online || available ? "从书签位置收听" : "本机未下载此位置", systemImage: "play.fill") {
          let version = reader.online ? reader.player.offline?.version : note.point.mediaVersionId
          let local = available && version == note.point.mediaVersionId ? version : nil
          if dismissOnPlay { dismiss() }
          reader.play(
            PlayRequest(book.id, title: book.title, position: note.point, download: local),
            preview: AlbumPreview(book)
          )
        }
        .disabled(!reader.online && !available)
        .buttonStyle(.borderless).font(.subheadline.weight(.medium))
      }
      if let error = reader.bookmarks.errors[note.id] {
        Text(error).font(.caption).foregroundStyle(Color.rust)
      }
      HStack {
        if reader.bookmarks.sending.contains(note.id) {
          ProgressView()
        } else {
          if reader.online {
            if reader.bookmarks.isWaiting(note) {
              Text("稍后自动重试").foregroundStyle(Color.muted)
            } else {
              Button("重试同步") { Task { await reader.bookmarks.retry(note) } }
            }
          }
          Spacer()
          Button("移除草稿", role: .destructive) { discarding = true }
        }
      }.buttonStyle(.borderless).font(.caption.weight(.medium))
    }
    .confirmationDialog("移除这条本机草稿？", isPresented: $discarding, titleVisibility: .visible) {
      Button("移除草稿", role: .destructive) {
        do { try reader.bookmarks.discard(note) } catch { reader.message = ReaderError.message(error) }
      }
    } message: {
      Text("不会删除已经提交到站点的书签。")
    }
  }
}
