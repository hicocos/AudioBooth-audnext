import Foundation
import Observation

/// A refreshed filter invalidates its old cursor and any late page. Keep the
/// last successful contents visible during a pull-to-refresh.
@MainActor @Observable
final class PageStore<Item: Decodable & Identifiable & Sendable> {
  private(set) var items: [Item] = []
  private(set) var nextCursor: String?
  private(set) var loading = false
  private(set) var loaded = false
  private(set) var problem: String?
  private(set) var retryMore = false
  @ObservationIgnored private var requestId = ReaderID()
  @ObservationIgnored private var known = Set<Item.ID>()
  @ObservationIgnored private(set) var visited = Set<String>()

  func cancelRead() {
    requestId = ReaderID()
    loading = false
  }

  func clear() {
    cancelRead()
    items = []
    known.removeAll()
    visited.removeAll()
    nextCursor = nil
    loaded = false
    problem = nil
    retryMore = false
  }

  /// Only a successful, current read can replace an offline index. An
  /// overlapping or locally filtered page is not evidence of end-of-list.
  @discardableResult
  func load(
    more: Bool = false,
    reset: Bool = false,
    _ request: @MainActor (String?) async throws -> Page<Item>
  ) async -> Bool {
    if reset { clear() }
    let append = more && !reset
    guard !append || (!loading && nextCursor != nil) else { return false }
    var cursor = append ? nextCursor : nil
    let id = ReaderID()
    requestId = id
    problem = nil
    retryMore = false
    loading = true
    defer { if requestId == id { loading = false } }
    do {
      var pending = Set<String>()
      // Bound extra reads on a changing collection. If the whole window
      // overlaps, keep a working "load more" cursor for the next tap.
      for attempt in 0..<3 {
        try Task.checkCancellation()
        guard requestId == id else { return false }
        if let cursor { pending.insert(cursor) }
        let page = try await request(cursor)
        try Task.checkCancellation()
        guard requestId == id else { return false }
        if let next = page.nextCursor {
          guard (1...4096).contains(next.utf8.count), !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !pending.contains(next), !append || !visited.contains(next)
          else { throw ReaderError.invalidResponse }
        }
        var unique = Set<Item.ID>()
        let fresh = page.items.filter { (!append || !known.contains($0.id)) && unique.insert($0.id).inserted }
        if attempt < 2, fresh.isEmpty, let next = page.nextCursor {
          cursor = next
          continue
        }
        if append {
          visited.formUnion(pending)
          known.formUnion(unique)
          if !fresh.isEmpty { items.append(contentsOf: fresh) }
        } else {
          visited = pending
          known = unique
          items = fresh
        }
        nextCursor = page.nextCursor
        loaded = true
        return true
      }
    } catch {
      if requestId == id && !Task.isCancelled {
        if (error as? ReaderError)?.removesPreview == true { clear() }
        retryMore = append && nextCursor != nil
        problem = ReaderError.message(error)
      }
    }
    return false
  }
}
