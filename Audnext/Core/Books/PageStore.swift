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
  @ObservationIgnored private var requestId = ReaderID()

  func cancelRead() {
    requestId = ReaderID()
    loading = false
  }

  func clear() {
    cancelRead()
    items = []
    nextCursor = nil
    loaded = false
    problem = nil
  }

  func load(
    more: Bool = false,
    reset: Bool = false,
    _ request: @MainActor (String?) async throws -> Page<Item>
  ) async {
    guard !more || (!loading && nextCursor != nil) else { return }
    let cursor = more ? nextCursor : nil
    let id = ReaderID()
    requestId = id
    if reset {
      nextCursor = nil
      items = []
      loaded = false
    }
    problem = nil
    loading = true
    defer { if requestId == id { loading = false } }
    do {
      let page = try await request(cursor)
      try Task.checkCancellation()
      guard requestId == id else { return }
      var seen = Set<Item.ID>()
      if more { seen.formUnion(items.map(\.id)) }
      let fresh = page.items.filter { seen.insert($0.id).inserted }
      if more { items.append(contentsOf: fresh) } else { items = fresh }
      nextCursor = fresh.isEmpty ? nil : page.nextCursor
      loaded = true
    } catch {
      if requestId == id && !Task.isCancelled {
        if (error as? ReaderError)?.removesPreview == true { clear() }
        problem = ReaderError.message(error)
      }
    }
  }
}
