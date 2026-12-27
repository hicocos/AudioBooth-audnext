import Foundation

/// Only the first page populates the rail. Appending a page never reshuffles
/// visible books or invalidates the featured selection during a gesture.
struct RecommendationDeck: Sendable {
  private(set) var cards: [BookSummary] = []
  private(set) var rail: [BookSummary] = []
  private(set) var cursor: String?
  private(set) var index = 0
  private var shown = Set<ReaderID>()
  private var previous = Set<String>()
  let seed: String

  var featured: BookSummary? { cards.indices.contains(index) ? cards[index] : nil }
  var needsPage: Bool { cursor != nil && index >= cards.count - 3 }

  init(scope: String, library: ReaderID?, day: Date = Date()) {
    seed = scope + (library?.description ?? "") + ListeningJournal.key(day)
  }

  mutating func append(_ page: Page<BookSummary>) {
    let fresh = page.items.filter { shown.insert($0.id).inserted }
      .map { (Wire.digest(Data((seed + $0.id.description).utf8)), $0) }
      .sorted { $0.0 < $1.0 }.map(\.1)
    cursor = nil
    guard !fresh.isEmpty else { return }
    if let next = page.nextCursor, previous.insert(next).inserted { cursor = next }
    if cards.isEmpty {
      rail = Array(fresh.dropFirst().prefix(max(3, min(12, fresh.count / 2))))
      cards = fresh.count > rail.count + 1 ? Array(fresh.prefix(1)) + Array(fresh.dropFirst(rail.count + 1)) : fresh
    } else {
      cards.append(contentsOf: fresh)
    }
  }

  mutating func step(backward: Bool = false) {
    guard !cards.isEmpty else { return }
    index = (index + (backward ? cards.count - 1 : 1)) % cards.count
  }
}

extension OfflineBook {
  var summary: BookSummary {
    BookSummary(
      itemId: book.id,
      title: book.title,
      availability: "local",
      mediaVersionId: id,
      durationMs: book.durationMs,
      cover: book.cover,
      card: nil,
      authors: book.authors
    )
  }
}
