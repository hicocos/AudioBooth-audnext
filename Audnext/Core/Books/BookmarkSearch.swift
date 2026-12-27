import Foundation

struct BookmarkSearch: Equatable, Sendable {
  let text: String
  let book: ReaderID?
  let byBook: Bool
  let pendingOnly: Bool
  let revision: Int
  let drafts: [ReaderID]

  struct Album: Identifiable, Sendable {
    let id: ReaderID
    let title: String
  }
  struct Output: Sendable {
    let albums: [Album]
    let pending: [PendingNote]
    let notes: [IndexedNote]
  }

  /// Build the title lookup once. Sorting it inside the picker comparator
  /// used to rebuild the entire dictionary for every pair of book IDs.
  func results(_ notes: [ReaderID: [IndexedNote]], pending: [PendingNote]) async throws -> Output {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !query.isEmpty { try await Task.sleep(for: .milliseconds(130)) }
    try Task.checkCancellation()
    var titles = notes.compactMapValues { $0.first?.title }
    for draft in pending { titles[draft.item] = draft.title }
    let albums = titles.map { Album(id: $0.key, title: $0.value) }.sorted {
      let order = $0.title.localizedStandardCompare($1.title)
      if order == .orderedSame { return $0.id.description < $1.id.description }
      return order == .orderedAscending
    }
    func matches(_ title: String, _ note: String, _ chapter: String?) -> Bool {
      query.isEmpty || title.localizedStandardContains(query) || note.localizedStandardContains(query)
        || chapter?.localizedStandardContains(query) == true
    }
    let drafts = pending.filter {
      (book == nil || book == $0.item) && matches($0.title, $0.text, $0.chapter)
    }
    var saved: [IndexedNote] = []
    if !pendingOnly {
      for album in albums where book == nil || book == album.id {
        try Task.checkCancellation()
        guard let entries = notes[album.id] else { continue }
        var visible: [IndexedNote] = []
        for (index, entry) in entries.enumerated() {
          if index.isMultiple(of: 128) { try Task.checkCancellation() }
          if matches(entry.title, entry.mark.note, entry.chapter) { visible.append(entry) }
        }
        if byBook {
          visible.sort { lhs, rhs in
            if lhs.mark.position.bookMs != rhs.mark.position.bookMs {
              return lhs.mark.position.bookMs < rhs.mark.position.bookMs
            }
            return lhs.mark.updatedAt > rhs.mark.updatedAt
          }
        }
        saved.append(contentsOf: visible)
      }
      if !byBook { saved.sort { $0.mark.updatedAt > $1.mark.updatedAt } }
    }
    try Task.checkCancellation()
    return Output(albums: albums, pending: drafts, notes: saved)
  }
}
