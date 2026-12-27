import Foundation
import Observation

enum PageMove { case open, forward, back, refresh, retry }

/// Keep only this page and its opaque anchors. A failed navigation can be
/// retried without discarding the last successful page or moving its cursor.
@MainActor @Observable
final class CatalogPages<Query: Equatable, Item: Decodable & Identifiable & Sendable> {
  private(set) var query: Query?
  private(set) var items: [Item] = []
  private(set) var problem: String?
  private(set) var busy = false
  private(set) var loaded = false
  private(set) var number = 1
  private(set) var total: Int?
  private var trail: [String] = []
  private var next: String?
  private var retryTarget: [String] = []
  @ObservationIgnored private var canCount = true
  @ObservationIgnored private var requestId = ReaderID()

  var canGoBack: Bool { !trail.isEmpty }
  var canGoForward: Bool { next != nil }

  func load(_ query: Query, move: PageMove = .open, fetch: @MainActor (String?, Bool) async throws -> Page<Item>) async
  {
    if query != self.query {
      guard move == .open || move == .refresh else { return }
      self.query = query
      clear()
    } else if busy || (move == .open && loaded) {
      return
    }
    var target = trail
    switch move {
    case .open, .refresh: break
    case .forward:
      guard let next else { return }
      target.append(next)
    case .back:
      guard !trail.isEmpty else { return }
      target.removeLast()
    case .retry: target = retryTarget
    }
    retryTarget = target
    let token = ReaderID()
    requestId = token
    busy = true
    problem = nil
    defer { if requestId == token { busy = false } }
    func firstPage() async throws -> Page<Item> {
      try Task.checkCancellation()
      do { return try await fetch(nil, canCount) } catch ReaderError.server(400, _, _) where canCount {
        guard requestId == token else { throw CancellationError() }
        try Task.checkCancellation()
        let page = try await fetch(nil, false)
        if requestId == token { canCount = false }
        return page
      }
    }
    do {
      let page: Page<Item>
      if let cursor = target.last {
        var result: Page<Item>?
        do { result = try await fetch(cursor, canCount) } catch ReaderError.server(400, _, _) { result = nil }
        guard requestId == token else { return }
        if let result, !result.items.isEmpty {
          page = result
        } else {
          // A deleted anchor can be a 400 or an empty page on older servers.
          target = []
          page = try await firstPage()
        }
      } else {
        page = try await firstPage()
      }
      try Task.checkCancellation()
      guard token == requestId else { return }
      var seen = Set<Item.ID>()
      items = page.items.filter { seen.insert($0.id).inserted }
      number = page.currentPage.flatMap { $0 > 0 ? $0 : nil } ?? target.count + 1
      total = page.totalPages.flatMap { $0 >= number ? $0 : nil }
      trail = target
      retryTarget = target
      next = page.nextCursor.flatMap { cursor in
        (items.isEmpty || cursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || target.contains(cursor))
          ? nil : cursor
      }
      loaded = true
    } catch {
      guard !Task.isCancelled && token == requestId else { return }
      if (error as? ReaderError)?.removesPreview == true { clear() }
      problem = ReaderError.message(error)
    }
  }

  private func clear() {
    requestId = ReaderID()
    trail = []
    items = []
    next = nil
    retryTarget = []
    loaded = false
    number = 1
    total = nil
    problem = nil
    busy = false
  }
}
