import Foundation

struct Bookmark: Codable, Identifiable, Sendable {
  let bookmarkId: ReaderID
  let itemId: ReaderID
  let revision: Int64
  let position: Position
  let note: String
  let updatedAt: Date
  var id: ReaderID { bookmarkId }
}

extension ReaderAPI {
  func bookmarks(for item: ReaderID, cursor: String? = nil) async throws -> Page<Bookmark> {
    try await page("items/\(item)/bookmarks", cursor: cursor)
  }

  func bookmarkSnapshot(for item: ReaderID) async throws -> [Bookmark] {
    var result: [Bookmark] = []
    var cursor: String?
    var ids = Set<ReaderID>()
    repeat {
      try Task.checkCancellation()
      let slice: Page<Bookmark> = try await page("items/\(item)/bookmarks", cursor: cursor, limit: 100)
      let fresh = slice.items.filter { $0.itemId == item && ids.insert($0.id).inserted }
      guard !fresh.isEmpty || slice.nextCursor == nil else { throw ReaderError.invalidResponse }
      result.append(contentsOf: fresh)
      cursor = slice.nextCursor
    } while cursor != nil
    return result
  }

  func saveBookmark(
    _ original: Bookmark? = nil,
    item: ReaderID,
    position: Position,
    note: String,
    key: ReaderID = ReaderID()
  ) async throws -> Bookmark {
    struct Edit: Encodable {
      let expectedRevision: Int64?
      let note: String
      let position: Position?
    }
    let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...2048).contains(text.unicodeScalars.count) else {
      throw ReaderError.explanation("书签内容需为 1 至 2048 个字。")
    }
    var path = "items/\(item)/bookmarks"
    if let original {
      guard original.itemId == item else { throw ReaderError.invalidResponse }
      path += "/\(original.id)"
    }
    let edit = Edit(expectedRevision: original?.revision, note: text, position: original == nil ? position : nil)
    let result: Bookmark = try await idempotent(
      Request(
        original == nil ? .post : .patch,
        path,
        body: Wire.encode(edit),
        key: key,
        status: original == nil ? 201 : 200
      )
    )
    guard result.itemId == item, !result.id.isEmpty, result.note == text,
      original == nil || original?.id == result.id, result.position == (original?.position ?? position)
    else { throw ReaderError.invalidResponse }
    return result
  }

  func deleteBookmark(_ bookmark: Bookmark) async throws {
    let path = "items/\(bookmark.itemId)/bookmarks/\(bookmark.id)"
    try await perform(
      Request(.delete, path, query: ["expected_revision": String(bookmark.revision)], key: ReaderID(), status: 204)
    )
  }

  func skipSettings(item: ReaderID) async throws -> SkipSettings {
    let settings: SkipSettings = try await get("items/\(item)/skip-settings")
    guard settings.itemId == item && settings.valid else { throw ReaderError.invalidResponse }
    return settings
  }

  func saveSkipSettings(
    _ original: SkipSettings,
    intro: Int,
    outro: Int,
    key: ReaderID = ReaderID()
  ) async throws -> SkipSettings {
    struct Change: Encodable {
      let expectedRevision: Int64
      let introSeconds: Int
      let outroSeconds: Int
    }
    guard original.valid, (0...180).contains(intro), (0...180).contains(outro) else {
      throw ReaderError.explanation("片头和片尾各可设置 0 至 180 秒。")
    }
    let update = Change(expectedRevision: original.revision, introSeconds: intro, outroSeconds: outro)
    let path = "items/\(original.itemId)/skip-settings"
    let result: SkipSettings = try await idempotent(Request(.put, path, body: Wire.encode(update), key: key))
    guard result.itemId == original.itemId, result.valid, result.revision == original.revision + 1,
      result.introSeconds == intro, result.outroSeconds == outro
    else {
      throw ReaderError.invalidResponse
    }
    return result
  }
}
