import SwiftUI

struct BookmarkIndexScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var query = ""
  @State private var byBook = false
  @State private var pendingOnly = false
  @State private var chosen: ReaderID?
  @State private var detail: BookDetail?
  @State private var loading: ReaderID?

  private var titles: [ReaderID: String] {
    var result = reader.journal.notes.compactMapValues { $0.first?.title }
    for note in reader.bookmarks.pending { result[note.item] = note.title }
    return result
  }

  private func matches(_ item: ReaderID, title: String, note: String, chapter: String?) -> Bool {
    guard chosen == nil || item == chosen else { return false }
    let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty || title.localizedStandardContains(key) || note.localizedStandardContains(key)
      || chapter?.localizedStandardContains(key) == true
  }

  private var visible: [IndexedNote] {
    guard !pendingOnly else { return [] }
    return reader.journal.notes.values.flatMap { $0 }
      .filter { matches($0.mark.itemId, title: $0.title, note: $0.mark.note, chapter: $0.chapter) }
      .sorted { lhs, rhs in
        if byBook {
          if lhs.title != rhs.title { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
          if lhs.mark.itemId != rhs.mark.itemId { return lhs.mark.itemId.description < rhs.mark.itemId.description }
          return lhs.mark.position.bookMs < rhs.mark.position.bookMs
        }
        return lhs.mark.updatedAt > rhs.mark.updatedAt
      }
  }

  var body: some View {
    let results = visible
    let pending = reader.bookmarks.pending.filter {
      matches($0.item, title: $0.title, note: $0.text, chapter: $0.chapter)
    }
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
      if !pending.isEmpty {
        Section("待同步") {
          ForEach(pending) { note in
            HStack {
              PendingNoteRow(note: note)
              JournalPlayButton(item: note.item, title: note.title, point: note.point)
            }
          }
        }
      }
      if pending.isEmpty && results.isEmpty {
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
        }
      }
    }
    .scrollContentBackground(.hidden).readerPage("我的书签")
    .searchable(text: $query, prompt: "搜索书名、章节或笔记")
    .toolbar {
      Menu {
        Toggle("仅待同步", isOn: $pendingOnly)
        Picker("专辑", selection: $chosen) {
          Text("全部专辑").tag(ReaderID?.none)
          ForEach(titles.keys.sorted { (titles[$0] ?? "") < (titles[$1] ?? "") }, id: \.self) { id in
            Text(titles[id] ?? "").tag(Optional(id))
          }
        }
      } label: {
        Image(systemName: "line.3.horizontal.decrease.circle")
      }.accessibilityLabel("筛选书签")
    }
    .sheet(item: $detail) { book in BookmarkSheet(book: book) }
    .task {
      await reader.journal.prepare()
      guard !Task.isCancelled else { return }
      for copy in reader.downloads.books.values where copy.valid && reader.journal.notes[copy.book.id] == nil {
        let marks = reader.downloads.storedBookmarks(copy.id)
        if !marks.isEmpty {
          reader.journal.index(
            marks,
            item: copy.book.id,
            title: copy.book.title,
            timeline: copy.manifest.timeline,
            complete: false
          )
        }
      }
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
