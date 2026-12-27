import Foundation

struct RecordExport: Decodable, Equatable, Sendable {
  enum State: String, Decodable, Sendable { case none, queued, ready, failed }
  let state: State
  let exportId: ReaderID?
  let expiresAt: Date?
  let pageNumber: Int64?
  let hasMore: Bool?
  let error: String?

  func validate() throws {
    if state == .none {
      guard exportId == nil, pageNumber == nil, expiresAt == nil, hasMore == nil, error == nil
      else { throw ReaderError.invalidResponse }
      return
    }
    guard let exportId, !exportId.isEmpty, expiresAt != nil, hasMore != nil, let pageNumber,
      (1...9_007_199_254_740_991).contains(pageNumber),
      error == (state == .failed ? "record_limit" : nil)
    else { throw ReaderError.invalidResponse }
  }

  func readyID(now: Date = Date()) throws -> ReaderID {
    try validate()
    guard state == .ready, let exportId, let expiresAt else {
      throw ReaderError.explanation("站点尚未准备好本卷，请刷新后再试。")
    }
    guard expiresAt > now else { throw ReaderError.explanation("本卷已过期，请刷新导出状态。") }
    return exportId
  }
}

/// Validate before offering a FileDocument. Keep the original JSON bytes,
/// including the exact note text and any server-specific history fields.
struct RecordVolume: Sendable {
  static let maximum = 16 * 1024 * 1024
  let data: Data
  let owner: ReaderIdentity
  let id: ReaderID
  let page: Int64
  let progress: Int
  let bookmarks: Int
  let history: Int

  private struct Envelope: Decodable {
    let userId: ReaderID
    let formatVersion: Int
    let pageNumber: Int64
    let hasMore: Bool
    let progress: Int
    let bookmarks: Int
    let history: Int
    private enum Field: CodingKey {
      case userId, formatVersion, pageNumber, hasMore, progress, bookmarks, history
    }
    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Field.self)
      func count(_ key: Field) throws -> Int {
        var rows = try fields.nestedUnkeyedContainer(forKey: key)
        guard let total = rows.count, total <= 2_000 else { throw ReaderError.invalidResponse }
        for _ in 0..<total {
          try Task.checkCancellation()
          _ = try rows.nestedContainer(keyedBy: Field.self)
        }
        return total
      }
      userId = try fields.decode(ReaderID.self, forKey: .userId)
      formatVersion = try fields.decode(Int.self, forKey: .formatVersion)
      pageNumber = try fields.decode(Int64.self, forKey: .pageNumber)
      hasMore = try fields.decode(Bool.self, forKey: .hasMore)
      progress = try count(.progress)
      bookmarks = try count(.bookmarks)
      history = try count(.history)
    }
  }

  // JSONDecoder can coalesce duplicate keys. Count the actual top-level
  // fields as well as requiring all seven known fields in the decoded data.
  private static func fieldCount(_ data: Data) -> Int {
    var depth = 0
    var count = 0
    var quoted = false
    var escaped = false
    for byte in data {
      if escaped { escaped = false; continue }
      if quoted && byte == 92 { escaped = true; continue }
      if byte == 34 { quoted.toggle(); continue }
      guard !quoted else { continue }
      switch byte {
      case 91, 123: depth += 1
      case 93, 125: depth -= 1
      case 58 where depth == 1: count += 1
      default: break
      }
    }
    return count
  }

  init(response: Response, for job: RecordExport, owner: ReaderIdentity) throws {
    let bytes = try response.check(200)
    guard bytes.count <= Self.maximum, response.mimeType?.lowercased() == "application/json",
      Self.fieldCount(bytes) == 7
    else { throw ReaderError.invalidResponse }
    let content = try Wire.decode(Envelope.self, from: bytes)
    try Task.checkCancellation()
    guard content.formatVersion == 1, content.userId == owner.userId,
      content.pageNumber == job.pageNumber, content.hasMore == job.hasMore
    else { throw ReaderError.explanation("导出内容与当前账号或卷号不符，请刷新导出状态。") }
    id = try job.readyID()
    self.owner = owner
    data = bytes
    page = content.pageNumber
    progress = content.progress
    bookmarks = content.bookmarks
    history = content.history
  }
}

extension ReaderAPI {
  func recordExport() async throws -> RecordExport {
    let result: RecordExport = try await get("me/export")
    try result.validate()
    return result
  }

  func queueExport(after previous: RecordExport? = nil) async throws -> ReaderID {
    struct Receipt: Decodable { let exportId: ReaderID }
    var path = "me/export"
    if let previous {
      let id = try previous.readyID()
      guard previous.hasMore == true else { throw ReaderError.explanation("本次导出已经是最后一卷。") }
      path += "/\(id)/next"
    }
    let response: Receipt = try await send(Request(.post, path, status: 202))
    guard !response.exportId.isEmpty, response.exportId != previous?.exportId else { throw ReaderError.invalidResponse }
    return response.exportId
  }

  func volume(for job: RecordExport) async throws -> RecordVolume {
    let id = try job.readyID()
    let response = try await response(Request(.get, "me/export/\(id)"))
    try Task.checkCancellation()
    return try RecordVolume(response: response, for: job, owner: identity)
  }
}
