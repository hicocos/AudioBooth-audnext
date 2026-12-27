import SwiftUI

struct BookmarkIndexScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var query = ""
  @State private var byBook = false
  @State private var pendingOnly = false
  @State private var chosen: ReaderID?
  @State private var detail: BookDetail?
  @State private var loading: ReaderID?

  @State private var prepared = false
  @State private var completed: BookmarkSearch?
  @State private var found: BookmarkSearch.Output?

  private var search: BookmarkSearch? {
    guard prepared else { return nil }
    return BookmarkSearch(
      text: query,
      book: chosen,
      byBook: byBook,
      pendingOnly: pendingOnly,
      revision: reader.journal.notesRevision,
      drafts: reader.bookmarks.pending.map(\.id)
    )
  }

  var body: some View {
    let input = search
    let waiting = input == nil || input != completed
    let results = found?.notes ?? []
    let pending = found?.pending ?? []
    List {
      Section {
        Picker("排列", selection: $byBook) {
          Text("最近更新").tag(false)
          Text("按书名和位置").tag(true)
        }.pickerStyle(.segmented)
        if chosen != nil || pendingOnly {
          Button("重置筛选", systemImage: "xmark.circle") {
            chosen = nil; pendingOnly = false
          }
        }
        if let issue = reader.journal.problem { StatusLine(issue) }
      } footer: {
        Text("汇总本机添加、下载和查看过的书签。打开专辑的书签页可获取站点最新内容。")
      }
      if waiting && found == nil { ProgressView("正在整理书签") }
      if !pending.isEmpty {
        Section("待同步") {
          ForEach(pending) { note in
            HStack {
              PendingNoteRow(note: note)
              JournalPlayButton(item: note.item, title: note.title, point: note.point)
            }
          }
        }.disabled(waiting)
      }
      if !waiting && pending.isEmpty && results.isEmpty {
        ContentUnavailableView("没有符合条件的书签", systemImage: "bookmark")
      } else if !results.isEmpty {
        Section("已保存 · \(results.count)") {
          ForEach(results) { row in
            HStack {
              Button {
                Task { await manage(row) }
              } label: {
                VStack(alignment: .leading, spacing: 6) {
                  Text(row.title).font(.headline).lineLimit(1)
                  Text(
                    [row.chapter, ListeningTime.clock(row.mark.position.bookMs)].compactMap { $0 }.joined(
                      separator: " · "
                    )
                  )
                  .font(.caption.monospacedDigit()).foregroundStyle(Color.forest).lineLimit(1)
                  Text(row.mark.note).lineLimit(4)
                  Text(row.mark.updatedAt, format: .dateTime.month().day().hour().minute()).font(.caption)
                    .foregroundStyle(Color.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
              }.buttonStyle(.plain).disabled(loading != nil)
              if loading == row.id {
                ProgressView()
              } else {
                JournalPlayButton(item: row.mark.itemId, title: row.title, point: row.mark.position)
              }
            }.padding(.vertical, 5)
          }
        }.disabled(waiting)
      }
    }
    .scrollContentBackground(.hidden).readerPage("我的书签")
    .searchable(text: $query, prompt: "搜索书名、章节或笔记")
    .toolbar {
      BookmarkExporter(results: waiting ? nil : found)
      Menu {
        Toggle("仅待同步", isOn: $pendingOnly)
        Picker("专辑", selection: $chosen) {
          Text("全部专辑").tag(ReaderID?.none)
          ForEach(found?.albums ?? []) { album in
            Text(album.title).tag(Optional(album.id))
          }
        }
      } label: {
        if waiting && found != nil {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "line.3.horizontal.decrease.circle")
        }
      }.accessibilityLabel("筛选书签")
    }
    .sheet(item: $detail) { book in BookmarkSheet(book: book) }
    .task {
      await reader.journal.prepare()
      guard !Task.isCancelled else { return }
      // Migrate old downloads that predate the per-album note index.
      let copies = reader.downloads.books
      for copy in copies.values where copy.valid && reader.journal.notes[copy.book.id] == nil {
        guard reader.downloads.allowed, reader.active, !Task.isCancelled else { break }
        let marks = await reader.downloads.files.readCompanion([Bookmark].self, named: copy.marksFile)
        if let marks, !marks.isEmpty, reader.active, !Task.isCancelled, reader.downloads.allowed,
          reader.downloads.books[copy.id]?.valid == true, reader.journal.notes[copy.book.id] == nil
        {
          reader.journal.index(
            marks,
            item: copy.book.id,
            title: copy.book.title,
            timeline: copy.manifest.timeline,
            complete: false
          )
        }
      }
      if !Task.isCancelled && reader.active { prepared = true }
    }
    .task(id: input) {
      guard let input else { return }
      guard let result = try? await input.results(reader.journal.notes, pending: reader.bookmarks.pending),
        !Task.isCancelled, input == search
      else { return }
      found = result
      completed = input
    }
  }

  private func manage(_ row: IndexedNote) async {
    guard loading == nil else { return }
    loading = row.id
    defer { loading = nil }
    do {
      if reader.online {
        detail = try await reader.api.book(row.mark.itemId)
      } else if let copy = reader.downloads.books[row.mark.position.mediaVersionId],
        copy.valid && copy.book.id == row.mark.itemId
      {
        detail = copy.book
      } else {
        reader.message = "联网后可查看此专辑的所有书签。"
      }
    } catch { reader.message = ReaderError.message(error) }
  }
}
