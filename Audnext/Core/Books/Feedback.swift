import Foundation

enum FeedbackCategory: String, Codable, CaseIterable, Sendable {
  case general, playback, metadata, dispute, request

  var label: String {
    switch self {
    case .general: "意见建议"
    case .playback: "播放问题"
    case .metadata: "书目纠错"
    case .dispute: "内容异议"
    case .request: "求书"
    }
  }

  var limit: Int { self == .request ? 1200 : 2000 }
}

struct FeedbackTopic: Sendable {
  let item: ReaderID
  let version: ReaderID?
  let title: String
  let playbackMs: Int64?

  init(_ book: BookDetail, at ms: Int64? = nil) {
    item = book.id
    version = book.mediaVersionId
    title = book.title
    playbackMs = ms
  }
}

struct FeedbackForm: Encodable, Sendable {
  let category: FeedbackCategory
  let message: String
  let source: String
  let itemId: ReaderID?
  let mediaVersionId: ReaderID?

  init(category: FeedbackCategory, message: String, topic: FeedbackTopic?) throws {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.contains("\0"), (1...category.limit).contains(text.unicodeScalars.count) else {
      throw ReaderError.explanation("请填写 1 至 \(category.limit) 个字的内容。")
    }
    if category == .request {
      guard topic == nil, let first = text.split(whereSeparator: \.isNewline).first,
        first.unicodeScalars.count <= 200
      else {
        throw ReaderError.explanation("求书单首行是作品名称，最多 200 字。")
      }
    }
    self.category = category
    self.message = text
    itemId = topic?.item
    mediaVersionId = topic?.version
    source = topic == nil ? "personal" : topic?.playbackMs == nil ? "detail" : "player"
  }
}

extension ReaderAPI {
  func feedback(cursor: String?) async throws -> Page<Feedback> {
    var query = ["recent": "true"]
    query["after"] = cursor
    let rows: [Feedback] = try await get("me/feedback", query: query)
    guard rows.count <= 50, rows.allSatisfy({ !$0.id.isEmpty && $0.id.description != cursor }) else {
      throw ReaderError.invalidResponse
    }
    return Page(items: rows, nextCursor: rows.count == 50 ? rows.last?.id.description : nil)
  }

  func sendFeedback(_ form: FeedbackForm) async throws {
    // This route has no idempotency contract. Never automatically replay a
    // submission if a successful response may have been lost.
    let entry: Feedback = try await send(Request(.post, "me/feedback", body: Wire.encode(form), status: 201))
    guard !entry.id.isEmpty, entry.message == form.message, entry.itemId == form.itemId else {
      throw ReaderError.invalidResponse
    }
  }

  func hideFeedback(_ entry: Feedback) async throws {
    guard let revision = entry.revision, revision >= 0 else { throw ReaderError.invalidResponse }
    try await perform(Request(.delete, "me/feedback/\(entry.id)", query: ["revision": String(revision)], status: 204))
  }

  func markReadThrough(_ id: ReaderID, messages: Bool) async throws {
    struct Update: Decodable { let updated: Int }
    let query = messages ? ["include_messages": "true"] : [:]
    let result: Update = try await send(Request(.put, "me/notifications/\(id)/read-through", query: query))
    guard result.updated >= 0 else { throw ReaderError.invalidResponse }
  }
}
