import Foundation

struct Page<Entry: Decodable & Sendable>: Decodable, Sendable {
  let items: [Entry]
  let nextCursor: String?
  var currentPage: Int? = nil
  var totalPages: Int? = nil

  func map<T: Decodable & Sendable>(_ transform: (Entry) -> T) -> Page<T> {
    Page<T>(items: items.map(transform), nextCursor: nextCursor, currentPage: currentPage, totalPages: totalPages)
  }
}

struct Account: Decodable, Sendable {
  struct Limits: Decodable, Sendable {
    let deviceLimit: Int
    let playbackLimit: Int
    let syncBatch: Int
  }
  let username: String
  let limits: Limits
  var avatarId: ReaderID?
  var administrator: Bool? = nil
  var preferences: AccountAppearance?
}

struct Library: Decodable, Identifiable, Sendable, Hashable {
  let libraryId: ReaderID
  let name: String
  let availability: String
  var id: ReaderID { libraryId }
}

struct NamedEntity: Codable, Identifiable, Sendable, Hashable {
  let id: ReaderID
  let name: String
  let volume: Int?
}

struct DiscoveryEntity: Decodable, Identifiable, Sendable, Hashable {
  let entityId: ReaderID
  let name: String
  let itemCount: Int
  var id: ReaderID { entityId }
}

enum EntityKind: String, CaseIterable, Sendable {
  case authors, narrators, series
  var label: String {
    switch self {
    case .authors: "作者"
    case .narrators: "演播者"
    case .series: "系列"
    }
  }
  var parameter: String {
    switch self {
    case .authors: "author_id"
    case .narrators: "narrator_id"
    case .series: "series_id"
    }
  }
}

struct Cover: Codable, Hashable, Sendable {
  let mediaVersionId: ReaderID
  let resourceId: ReaderID
  let url: String

  init?(path: String?) {
    guard let path else { return nil }
    let parts = path.split(separator: "/")
    guard parts.count == 6, let version = ReaderID(String(parts[3])), let cover = ReaderID(String(parts[5])),
      !version.isEmpty, !cover.isEmpty, path == "/api/v1/media/\(version)/covers/\(cover)"
    else { return nil }
    mediaVersionId = version
    resourceId = cover
    url = path
  }

  var path: String? {
    guard Cover(path: url) == self else { return nil }
    return "media/\(mediaVersionId)/covers/\(resourceId)"
  }
}

struct BookSummary: Codable, Identifiable, Sendable {
  struct Card: Codable, Sendable {
    let authors: [String]
    let narrators: [String]
    let hasAudio: Bool
    let favorite: Bool
    let completed: Bool
    let progressMs: Int64?
    let seriesVolume: Int?
  }
  let itemId: ReaderID
  let title: String
  let availability: String
  let mediaVersionId: ReaderID?
  let durationMs: Int64?
  let cover: Cover?
  let card: Card?
  let authors: [NamedEntity]?
  var id: ReaderID { itemId }
  var author: String {
    let names = card?.authors ?? authors?.map(\.name) ?? []
    if !names.isEmpty { return names.joined(separator: "、") }
    if let names = card?.narrators, !names.isEmpty { return names.joined(separator: "、") + " 演播" }
    return ListeningTime.duration(durationMs)
  }
}

struct BookDetail: Codable, Identifiable, Sendable {
  struct Bibliography: Codable, Sendable {
    let subtitle: String?
    let genres: [String]?
  }
  struct Permissions: Codable, Sendable {
    let play: Bool
    let download: Bool
  }
  let itemId: ReaderID
  let libraryId: ReaderID?
  let bibliography: Bibliography?
  let title: String
  let availability: String
  let mediaVersionId: ReaderID?
  let durationMs: Int64?
  let cover: Cover?
  let authors: [NamedEntity]
  let narrators: [NamedEntity]
  let series: [NamedEntity]
  let tags: [String]
  let description: String?
  let favorite: Bool
  let permissions: Permissions
  let timeline: Timeline?

  var id: ReaderID { itemId }
  var author: String { authors.map(\.name).joined(separator: "、") }
  var narrator: String { narrators.map(\.name).joined(separator: "、") }
  var canPlay: Bool { availability == "available" && permissions.play && timeline != nil }

  func checkedTimeline() throws -> Timeline {
    guard canPlay, let timeline, timeline.mediaVersionId == mediaVersionId, timeline.durationMs == durationMs
    else { throw ReaderError.unavailable }
    return timeline
  }
}

struct PreviewInfo: Decodable, Sendable {
  let coverUrl: String?
  let durationMs: Int64?
  let playable: Bool
  let versionMatches: Bool?
  var cover: Cover? { Cover(path: coverUrl) }
}

struct ContinuingBook: Decodable, Identifiable, Sendable {
  let itemId: ReaderID
  let title: String
  let position: Position
  let revision: Int64
  let preview: PreviewInfo?
  var id: ReaderID { itemId }
}

struct LibraryHome: Decodable, Sendable {
  struct Counts: Codable, Sendable {
    let readableItems: Int
    let completedItems: Int
    let inProgressItems: Int
  }
  let counts: Counts
  let recentlyAdded: [BookSummary]
  let continueSeries: [BookSummary]

  // Each rail owns its own selection and scroll position. The same title
  // can occur on both rails, but each row ID must be unique within a rail.
  init(counts: Counts, recentlyAdded: [BookSummary], continueSeries: [BookSummary]) {
    func unique(_ books: [BookSummary]) -> [BookSummary] {
      var seen = Set<ReaderID>()
      return books.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }
    self.counts = counts
    self.recentlyAdded = unique(recentlyAdded)
    self.continueSeries = unique(continueSeries)
  }

  private enum CodingKeys: CodingKey { case counts, recentlyAdded, continueSeries }

  init(from decoder: Decoder) throws {
    let data = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      counts: data.decode(Counts.self, forKey: .counts),
      recentlyAdded: data.decode([BookSummary].self, forKey: .recentlyAdded),
      continueSeries: data.decode([BookSummary].self, forKey: .continueSeries)
    )
  }
}

struct ShelfEntry: Decodable, Sendable {
  let item: BookSummary
}

struct ReadingProgress: Codable, Sendable {
  let itemId: ReaderID
  let revision: Int64
  let position: Position?
}

struct Completion: Codable, Sendable {
  let itemId: ReaderID
  let revision: Int64
  let completed: Bool
}

struct CatalogFilter: Hashable, Sendable {
  enum Sort: String, CaseIterable {
    case title, relevance, recent, volume
    var label: String {
      switch self {
      case .title: "书名"
      case .relevance: "相关度"
      case .recent: "最近入库"
      case .volume: "卷序"
      }
    }
  }
  enum Listening: String, CaseIterable {
    case all
    case notStarted = "not_started"
    case inProgress = "in_progress"
    case completed
    var label: String {
      switch self {
      case .all: "全部"
      case .notStarted: "未开始"
      case .inProgress: "在听"
      case .completed: "已听完"
      }
    }
  }

  var library: ReaderID?
  var text = ""
  var sort = Sort.title
  var listening = Listening.all
  var entity: ReaderID?
  var kind: EntityKind?

  func query() throws -> [String: String] {
    let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard q.count <= 128 else { throw ReaderError.explanation("搜索内容请控制在 128 个字以内。") }
    var values = ["cards": "true", "has_audio": "true", "availability": "available"]
    if !q.isEmpty { values["q"] = q }
    values["sort"] = (sort == .relevance && q.isEmpty ? Sort.title : sort).rawValue
    if let library { values["library_id"] = library.description }
    if let kind, let entity { values[kind.parameter] = entity.description }
    if listening != .all { values["listening"] = listening.rawValue }
    return values
  }
}
