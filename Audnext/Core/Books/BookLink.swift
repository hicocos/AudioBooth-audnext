import Foundation

/// The web reader and Android use a fragment route. No resource URL, session
/// or credential is ever accepted. Opening a link still requires a book read.
struct BookLink: Hashable, Sendable {
  let origin: Origin
  let item: ReaderID
  let atMs: Int64?
  let version: ReaderID?

  init(origin: Origin, item: ReaderID, point: Position? = nil) {
    self.origin = origin
    self.item = item
    atMs = point?.bookMs
    version = point?.mediaVersionId
  }

  var address: URL? {
    guard !origin.isLocalHTTP else { return nil }
    var text = origin.value + "/app/#/reader/book/\(item)"
    if let atMs, let version { text += "?at_ms=\(atMs)&version=\(version)" }
    return URL(string: text)
  }

  init?(_ raw: String) {
    guard raw.utf8.count <= 4096 else { return nil }
    let lines = raw.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { $0.hasPrefix("https://") }
    guard lines.count == 1, let line = lines.first, !line.contains("\\"), !line.contains("%"),
      var parts = URLComponents(string: line), parts.user == nil, parts.password == nil, parts.query == nil,
      ["", "/", "/app", "/app/"].contains(parts.path), let path = parts.percentEncodedFragment,
      path.hasPrefix("/reader/book/")
    else { return nil }
    parts.fragment = nil
    parts.path = ""
    guard let site = parts.string, let origin = try? Origin(site) else { return nil }
    self.origin = origin
    let components = path.dropFirst("/reader/book/".count).split(
      separator: "?",
      maxSplits: 1,
      omittingEmptySubsequences: false
    )
    guard let id = components.first, id.count == 36, let item = ReaderID(String(id)), !item.isEmpty else { return nil }
    self.item = item
    if components.count == 1 {
      atMs = nil
      version = nil
      return
    }
    let fields = components[1].split(separator: "&", omittingEmptySubsequences: false)
    guard fields.count == 2, fields[0].hasPrefix("at_ms="), fields[1].hasPrefix("version=") else { return nil }
    let digits = fields[0].dropFirst(6)
    let edition = String(fields[1].dropFirst(8))
    guard (1...16).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
      let ms = Int64(digits), ms <= 9_007_199_254_740_991, edition.count == 36,
      let version = ReaderID(edition), !version.isEmpty
    else { return nil }
    atMs = ms
    self.version = version
  }

  func point(in timeline: Timeline?) -> Position? {
    guard let timeline, version == timeline.mediaVersionId, let atMs,
      (0..<timeline.durationMs).contains(atMs)
    else { return nil }
    return timeline.position(at: atMs)
  }
}
