import Foundation

extension ReaderAPI {
  func page<T: Decodable & Sendable>(
    _ path: String,
    query: [String: String] = [:],
    cursor: String? = nil,
    limit: Int = 24
  ) async throws -> Page<T> {
    var query = query
    query["limit"] = String(limit)
    query["cursor"] = cursor
    let page: Page<T> = try await get(path, query: query)
    guard page.items.count <= limit else { throw ReaderError.invalidResponse }
    if let next = page.nextCursor {
      guard !page.items.isEmpty, next != cursor, (1...4096).contains(next.utf8.count) else {
        throw ReaderError.invalidResponse
      }
    }
    return page
  }

  func account() async throws -> Account { try await get("me") }

  func libraries() async throws -> [Library] {
    var seen = Set<ReaderID>()
    var visited = Set<String>()
    var result: [Library] = []
    var cursor: String?
    repeat {
      try Task.checkCancellation()
      let current: Page<Library> = try await page("libraries", cursor: cursor, limit: 100)
      if let next = current.nextCursor {
        guard !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          visited.insert(next).inserted, visited.count <= 256
        else { throw ReaderError.invalidResponse }
      }
      result += current.items.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
      cursor = current.nextCursor
    } while cursor != nil
    return result
  }

  func home(library: ReaderID?) async throws -> LibraryHome {
    var query = ["recent_limit": "12"]
    query["library_id"] = library?.description
    return try await get("me/library-home", query: query)
  }

  func continuing(library: ReaderID?, cursor: String? = nil) async throws -> Page<ContinuingBook> {
    var query = ["preview": "true"]
    query["library_id"] = library?.description
    return try await page("me/continue", query: query, cursor: cursor)
  }

  func hideRecent(_ entry: ContinuingBook) async throws {
    guard !entry.id.isEmpty, (0...9_007_199_254_740_991).contains(entry.revision) else {
      throw ReaderError.invalidResponse
    }
    let query = ["shelf": "in_progress", "revision": String(entry.revision)]
    try await perform(Request(.delete, "me/recent/\(entry.id)", query: query, status: 204))
  }

  func books(
    _ filter: CatalogFilter,
    cursor: String? = nil,
    numbered: Bool = false,
    limit: Int = 24
  ) async throws -> Page<BookSummary> {
    var query = try filter.query()
    if numbered { query["include_total"] = "true" }
    return try await page("items", query: query, cursor: cursor, limit: limit)
  }

  func entities(
    _ kind: EntityKind,
    library: ReaderID?,
    text: String,
    cursor: String? = nil,
    numbered: Bool = false
  ) async throws -> Page<DiscoveryEntity> {
    var query = ["kind": kind.rawValue, "availability": "available"]
    let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard q.count <= 128 else { throw ReaderError.explanation("搜索内容请控制在 128 个字以内。") }
    if numbered { query["include_total"] = "true" }
    if !q.isEmpty { query["q"] = q }
    query["library_id"] = library?.description
    return try await page("discovery/entities", query: query, cursor: cursor)
  }

  func book(_ id: ReaderID, cacheDetails: Bool = false) async throws -> BookDetail {
    guard !id.isEmpty else { throw ReaderError.invalidResponse }
    let before = bookRevocations[id]
    let ticket = cacheDetails ? await cache.startAlbum(id) : nil
    do {
      let item: BookDetail = try await get("items/\(id)")
      try Task.checkCancellation()
      // A denied response from another screen supersedes every older grant.
      guard before == bookRevocations[id] else { throw ReaderError.unavailable }
      guard id == item.id, !item.title.isEmpty else { throw ReaderError.invalidResponse }
      if let timeline = item.timeline {
        guard item.mediaVersionId == timeline.mediaVersionId, item.durationMs == timeline.durationMs else {
          throw ReaderError.invalidResponse
        }
      }
      if let ticket {
        // Leave the disk write independent of a fast pop gesture. A more
        // recent read, sign-out or permission denial cancels the ticket.
        Task(priority: .utility) { [cache] in await cache.storeAlbum(item, ticket: ticket) }
      }
      return item
    } catch {
      if let failure = error as? ReaderError, failure.deniesBook {
        await forgetAlbum(id)
      } else if let ticket {
        await cache.cancelAlbum(id, ticket: ticket)
      }
      throw error
    }
  }

  func cover(_ cover: Cover, size: Int) async throws -> Data {
    guard let path = cover.path, [120, 240, 360, 480].contains(size) else { throw ReaderError.invalidResponse }
    return try await data(Request(.get, "\(path)/\(size)"))
  }

  func shelf(cursor: String? = nil) async throws -> Page<BookSummary> {
    let entries: Page<ShelfEntry> = try await page(
      "me/shelf",
      query: ["cards": "true", "recent": "true"],
      cursor: cursor
    )
    return entries.map(\.item)
  }

  func setFavorite(_ favorite: Bool, item: ReaderID) async throws {
    let path = "me/shelf/\(item)"
    if favorite {
      let result: ShelfEntry = try await send(Request(.put, path))
      guard result.item.id == item else { throw ReaderError.invalidResponse }
    } else {
      try await perform(Request(.delete, path, status: 204))
    }
  }

  func progress(_ item: ReaderID) async throws -> ReadingProgress {
    let progress: ReadingProgress = try await get("items/\(item)/progress")
    guard progress.itemId == item, (0...9_007_199_254_740_991).contains(progress.revision)
    else { throw ReaderError.invalidResponse }
    return progress
  }

  func completion(_ item: ReaderID) async throws -> Completion {
    let result: Completion = try await get("items/\(item)/completion")
    guard result.itemId == item, (0...9_007_199_254_740_991).contains(result.revision) else {
      throw ReaderError.invalidResponse
    }
    return result
  }

  func toggleCompletion(_ current: Completion, key: ReaderID = ReaderID()) async throws -> Completion {
    struct Change: Encodable {
      let expectedRevision: Int64
      let completed: Bool
    }
    let body = try Wire.encode(Change(expectedRevision: current.revision, completed: !current.completed))
    let result: Completion = try await idempotent(
      Request(.put, "items/\(current.itemId)/completion", body: body, key: key)
    )
    guard result.itemId == current.itemId, result.completed != current.completed,
      result.revision > current.revision
    else { throw ReaderError.invalidResponse }
    return result
  }
}
