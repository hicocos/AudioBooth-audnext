import CoreFoundation
import Foundation

struct CaptionScope: Hashable, Codable, Sendable {
  let book: ReaderID
  let version: ReaderID
  let track: ReaderID?
  let lower: Int64
  let upper: Int64

  init(book: ReaderID, timeline: Timeline, singleAt ms: Int64?) {
    self.book = book
    version = timeline.mediaVersionId
    let audio = ms.map(timeline.track(at:))
    track = audio?.id
    lower = audio?.offsetMs ?? 0
    upper = audio?.endMs ?? timeline.durationMs
  }

  var file: String { "\(book)-\(version)-\(track?.description ?? "book").captions.json" }
}

struct CaptionLine: Codable, Identifiable, Equatable, Sendable {
  let start: Int64
  let end: Int64
  let text: String
  var id: Int64 { start }
}

struct CaptionFile: Codable, Sendable {
  struct Location: Equatable {
    let selected: Int?
    let nearby: Int
  }
  let scope: CaptionScope
  let filename: String
  let lines: [CaptionLine]
  var shift: Int64 = 0

  func allows(_ offset: Int64) -> Bool {
    guard let first = lines.first, let last = lines.last else { return false }
    return offset > scope.lower - last.end && offset < scope.upper - first.start
  }

  func valid(for target: CaptionScope) -> Bool {
    guard scope == target, !lines.isEmpty, lines.count <= 50_000 else { return false }
    var end = target.lower
    for line in lines {
      guard line.start >= end, line.end > line.start, line.end <= target.upper,
        !line.text.isEmpty, line.text.count <= 2048
      else { return false }
      end = line.end
    }
    return allows(shift)
  }

  func active(at ms: Int64) -> Int? {
    location(at: ms)?.selected
  }

  /// A gap has no active cue, but "locate" should still have a destination.
  func location(at ms: Int64) -> Location? {
    guard !lines.isEmpty, ms >= scope.lower && ms < scope.upper else { return nil }
    let target = ms - shift
    var low = 0
    var high = lines.count
    while low < high {
      let mid = (low + high) / 2
      if lines[mid].start <= target { low = mid + 1 } else { high = mid }
    }
    if low > 0 && lines[low - 1].end > target { return Location(selected: low - 1, nearby: low - 1) }
    if low == 0 { return Location(selected: nil, nearby: 0) }
    if low == lines.count { return Location(selected: nil, nearby: low - 1) }
    let near = target - lines[low - 1].end < lines[low].start - target ? low - 1 : low
    return Location(selected: nil, nearby: near)
  }

  func start(_ line: CaptionLine) -> Int64 {
    min(scope.upper - 1, max(scope.lower, line.start + shift))
  }
}

enum CaptionParser {
  static let maxBytes = 4 * 1024 * 1024
  private struct Draft {
    let start: Int64
    let end: Int64?
    let text: String
  }
  private static let tooLong = ReaderError.explanation("字幕过长，请按单集拆分。")
  private static let invalid = ReaderError.explanation("无法识别时间轴，请选择 SRT、VTT 或 LRC 字幕。")

  private static func decode(_ bytes: Data) throws -> String {
    guard (1...maxBytes).contains(bytes.count) else { throw ReaderError.explanation("请选择不超过 4 MB 的字幕文件。") }
    if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
      guard let value = String(data: bytes, encoding: .utf16) else { throw invalid }
      return value
    }
    if let value = String(data: bytes, encoding: .utf8) { return value }
    #if canImport(Darwin)
    let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0632))
    if let value = String(data: bytes, encoding: gb18030) { return value }
    #endif
    throw invalid
  }

  static func timestamp(_ value: String) -> Int64? {
    let input = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
    let parts = input.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count) else { return nil }
    let fields = parts[0].split(separator: ":", omittingEmptySubsequences: false)
    guard (2...3).contains(fields.count) else { return nil }
    var seconds: Int64 = 0
    for (index, field) in fields.enumerated() {
      guard (1...6).contains(field.count), field.utf8.allSatisfy({ (48...57).contains($0) }),
        let number = Int64(field), index == 0 || number < 60
      else { return nil }
      seconds = seconds * 60 + number
    }
    if parts.count == 1 { return seconds * 1000 }
    let fraction = parts[1]
    guard (1...3).contains(fraction.count), fraction.utf8.allSatisfy({ (48...57).contains($0) }),
      let number = Int64(fraction)
    else { return nil }
    return seconds * 1000 + number * [100, 10, 1][fraction.count - 1]
  }

  private static func plain(_ content: String) -> String {
    var result = content
    if content.contains("<") || content.contains("{") {
      result = content.replacingOccurrences(
        of: #"</?[A-Za-z0-9][^<>]{0,150}>|<\d{1,6}:\d{2}(?::\d{2})?[.,]\d{1,3}>|\{\\[^}]{1,200}\}"#,
        with: "",
        options: .regularExpression
      )
    }
    result = result.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    return String(result.prefix(2048))
  }

  private static func timed(_ rows: [Substring]) throws -> [Draft] {
    var entries: [Draft] = []
    var i = 0
    while i < rows.count {
      if i % 128 == 0 { try Task.checkCancellation() }
      let header = rows[i].trimmingCharacters(in: .whitespaces)
      i += 1
      if header.hasPrefix("NOTE ") || ["NOTE", "STYLE", "REGION"].contains(header) {
        while i < rows.count && !rows[i].isEmpty { i += 1 }
        continue
      }
      guard let arrow = header.range(of: "-->"), let start = timestamp(String(header[..<arrow.lowerBound])),
        let right = header[arrow.upperBound...].split(whereSeparator: \.isWhitespace).first,
        let end = timestamp(String(right)), end > start
      else { continue }
      var text = ""
      while i < rows.count && !rows[i].contains("-->") {
        let row = rows[i]
        i += 1
        if row.allSatisfy(\.isWhitespace) { break }
        if !text.isEmpty, row.allSatisfy(\.isNumber), i < rows.count, rows[i].contains("-->") { break }
        if text.count < 2048 { text += String(row.prefix(2048)) + "\n" }
      }
      let content = plain(text)
      if !content.isEmpty { entries.append(Draft(start: start, end: end, text: content)) }
      guard entries.count <= 50_000 else { throw tooLong }
    }
    return entries
  }

  private static func stamped(_ rows: [Substring]) throws -> [Draft] {
    var offset: Int64 = 0
    for row in rows where row.prefix(8).lowercased() == "[offset:" {
      if let right = row.firstIndex(of: "]"),
        let value = Int64(row[..<right].dropFirst(8).trimmingCharacters(in: .whitespaces)),
        (-99_999_999...99_999_999).contains(value)
      {
        offset = value; break
      }
    }
    var entries: [Draft] = []
    var expanded = 0
    for (i, row) in rows.enumerated() {
      if i % 128 == 0 { try Task.checkCancellation() }
      var times: [Int64] = []
      var rest = row.drop(while: \.isWhitespace)
      while rest.first == "[", let close = rest.prefix(32).firstIndex(of: "]") {
        var raw = String(rest[..<close].dropFirst())
        if !raw.contains(".") && !raw.contains(","), raw.filter({ $0 == ":" }).count == 2,
          let last = raw.lastIndex(of: ":")
        {
          raw.replaceSubrange(last...last, with: ".")
        }
        if let time = timestamp(raw) { times.append(time) }
        guard times.count <= 100 else { throw tooLong }
        rest = rest[rest.index(after: close)...].drop(while: \.isWhitespace)
      }
      guard !times.isEmpty else { continue }
      let content = plain(String(rest.prefix(4096)))
      if content.isEmpty { continue }
      expanded += content.utf8.count * times.count
      guard expanded <= maxBytes, entries.count + times.count <= 50_000 else { throw tooLong }
      entries.append(contentsOf: times.map { Draft(start: max(0, $0 - offset), end: nil, text: content) })
    }
    return entries
  }

  static func parse(_ bytes: Data, filename: String, scope: CaptionScope) throws -> CaptionFile {
    let raw = try decode(bytes)
    let text = raw.first == "\u{feff}" ? raw.dropFirst() : raw[...]
    guard text.utf8.lazy.filter({ $0 == 10 || $0 == 13 }).prefix(500001).count <= 500_000 else { throw tooLong }
    let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    var parsed = try text.contains("-->") ? timed(rows) : []
    if parsed.isEmpty { parsed = try stamped(rows) }
    guard !parsed.isEmpty else { throw invalid }
    let length = scope.upper - scope.lower
    let sorted = parsed.filter { $0.start < length }.sorted { $0.start < $1.start }
    guard !sorted.isEmpty else { throw ReaderError.explanation("字幕时间超出了当前音频，请检查文件和字幕范围。") }
    var result: [CaptionLine] = []
    var i = 0
    while i < sorted.count {
      let time = sorted[i].start
      var end: Int64?
      var text = ""
      var seen = Set<String>()
      while i < sorted.count && sorted[i].start == time {
        let row = sorted[i]
        if let last = row.end { end = max(last, end ?? 0) }
        if text.count < 2048, seen.insert(row.text).inserted {
          if !text.isEmpty { text += "\n" }
          text += row.text
        }
        i += 1
      }
      let limit = i < sorted.count ? sorted[i].start : length
      result.append(
        CaptionLine(
          start: scope.lower + time,
          end: scope.lower + min(limit, end ?? limit),
          text: String(text.prefix(2048))
        )
      )
    }
    return CaptionFile(scope: scope, filename: String(filename.prefix(160)), lines: result)
  }
}

actor CaptionLibrary {
  private let files: DeviceFiles
  init(files: DeviceFiles) { self.files = files }

  func read(_ scope: CaptionScope) throws -> CaptionFile? {
    guard let saved: CaptionFile = try files.load(scope.file) else { return nil }
    guard saved.valid(for: scope) else { throw ReaderError.explanation("字幕副本无效，请重新导入。") }
    return saved
  }

  func save(_ document: CaptionFile) throws {
    guard document.valid(for: document.scope) else { throw ReaderError.explanation("字幕校时超出了当前音频范围。") }
    try files.save(document, as: document.scope.file)
  }

  func remove(_ scope: CaptionScope) throws { try files.remove(scope.file) }
  func removeAll() throws {
    for file in try files.names(ending: ".captions.json") { try files.remove(file) }
  }

  #if os(iOS)
  func open(_ url: URL, scope: CaptionScope) throws -> CaptionFile {
    guard url.isFileURL else { throw ReaderError.invalidResponse }
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    do {
      let stream = try FileHandle(forReadingFrom: url)
      defer { try? stream.close() }
      let bytes = try stream.read(upToCount: CaptionParser.maxBytes + 1) ?? Data()
      return try CaptionParser.parse(bytes, filename: url.lastPathComponent, scope: scope)
    } catch let error as ReaderError { throw error } catch {
      throw ReaderError.explanation("无法读取文件，请在「文件」中确认已下载到本机后重试。")
    }
  }
  #endif
}
