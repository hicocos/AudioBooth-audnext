import Foundation

struct Position: Codable, Equatable, Sendable {
  let mediaVersionId: ReaderID
  let trackId: ReaderID
  let trackMs: Int64
  let bookMs: Int64
}

struct Track: Codable, Identifiable, Hashable, Sendable {
  let trackId: ReaderID
  let ordinal: Int
  let offsetMs: Int64
  let durationMs: Int64
  let label: String?
  var id: ReaderID { trackId }
  var title: String {
    if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return label }
    return "第 \(ordinal) 集"
  }
}

struct Chapter: Codable, Identifiable, Equatable, Sendable {
  let chapterId: ReaderID
  let title: String
  let startMs: Int64
  let endMs: Int64
  var id: ReaderID { chapterId }
  var durationMs: Int64 { endMs - startMs }
}

/// All player, bookmark and sync positions are on the same whole-book clock.
/// A validated timeline cannot have a missing track or a hole in its audio.
struct Timeline: Codable, Equatable, Sendable {
  let mediaVersionId: ReaderID
  let durationMs: Int64
  let tracks: [Track]
  let chapters: [Chapter]
  let sections: [Chapter]
  private let lastEnds: [Int64]

  enum CodingKeys: String, CodingKey { case mediaVersionId, durationMs, tracks, chapters }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      mediaVersionId: values.decode(ReaderID.self, forKey: .mediaVersionId),
      durationMs: values.decode(Int64.self, forKey: .durationMs),
      tracks: values.decode([Track].self, forKey: .tracks),
      chapters: values.decode([Chapter].self, forKey: .chapters)
    )
  }

  init(mediaVersionId: ReaderID, durationMs: Int64, tracks: [Track], chapters: [Chapter] = []) throws {
    guard !mediaVersionId.isEmpty, !tracks.isEmpty, (1...9_007_199_254_740_991).contains(durationMs)
    else { throw ReaderError.invalidResponse }
    var identifiers = Set<ReaderID>()
    var end: Int64 = 0
    for (index, track) in tracks.enumerated() {
      guard !track.id.isEmpty, identifiers.insert(track.id).inserted, track.ordinal == index + 1,
        track.offsetMs == end, track.durationMs > 0, track.durationMs <= durationMs - end
      else { throw ReaderError.invalidResponse }
      end += track.durationMs
    }
    guard end == durationMs else { throw ReaderError.invalidResponse }
    self.mediaVersionId = mediaVersionId
    self.durationMs = durationMs
    self.tracks = tracks
    self.chapters = chapters
    sections =
      chapters.isEmpty
      ? tracks.map {
        Chapter(chapterId: $0.id, title: $0.title, startMs: $0.offsetMs, endMs: $0.offsetMs + $0.durationMs)
      } : chapters
    var start: Int64 = 0
    var latest: Int64 = 0
    identifiers.removeAll()
    lastEnds = try sections.map { section in
      guard section.startMs >= start, section.endMs > section.startMs, section.endMs <= durationMs,
        identifiers.insert(section.id).inserted
      else { throw ReaderError.invalidResponse }
      start = section.startMs
      latest = max(latest, section.endMs)
      return latest
    }
  }

  private func lowerBound(_ size: Int, _ match: (Int) -> Bool) -> Int {
    var low = 0
    var high = size
    while low < high {
      let mid = low + (high - low) / 2
      if match(mid) { high = mid } else { low = mid + 1 }
    }
    return low
  }

  func track(at ms: Int64) -> Track {
    let next = lowerBound(tracks.count) { tracks[$0].offsetMs > ms }
    return tracks[max(0, next - 1)]
  }

  func position(at ms: Int64) -> Position {
    let time = min(max(ms, 0), durationMs)
    let track = track(at: time)
    return Position(mediaVersionId: mediaVersionId, trackId: track.id, trackMs: time - track.offsetMs, bookMs: time)
  }

  func contains(_ position: Position) -> Bool { self.position(at: position.bookMs) == position }

  // Embedded chapters can overlap or leave gaps. Prefix maxima make the first
  // chapter containing a position searchable even when end times are unsorted.
  func chapterIndex(at ms: Int64) -> Int? {
    let time = min(ms, durationMs - 1)
    let index = lowerBound(sections.count) { lastEnds[$0] > time }
    guard sections.indices.contains(index), sections[index].startMs <= time else { return nil }
    return index
  }

  func chapter(at ms: Int64) -> Chapter? { chapterIndex(at: ms).map { sections[$0] } }

  func next(after ms: Int64) -> Int64? {
    let index = lowerBound(sections.count) { sections[$0].startMs > ms }
    return sections.indices.contains(index) ? sections[index].startMs : nil
  }

  func previous(before ms: Int64) -> Int64 {
    let index = chapterIndex(at: ms) ?? lowerBound(sections.count) { sections[$0].startMs >= ms }
    return index > 0 ? sections[index - 1].startMs : 0
  }
}

struct SkipSettings: Codable, Sendable, Equatable {
  let itemId: ReaderID
  let revision: Int64
  let introSeconds: Int
  let outroSeconds: Int

  func audibleRange(of chapter: Chapter) -> Range<Int64> {
    let start = chapter.startMs + Int64(min(180, max(0, introSeconds))) * 1000
    let end = chapter.endMs - Int64(min(180, max(0, outroSeconds))) * 1000
    return start < end ? start..<end : chapter.startMs..<chapter.endMs
  }

  /// Only apply on natural transitions. Explicit seeks retain their timestamp.
  func start(in timeline: Timeline, at ms: Int64) -> Int64 {
    guard let chapter = timeline.chapter(at: ms) else { return ms }
    return max(ms, audibleRange(of: chapter).lowerBound)
  }
}

enum ListeningTime {
  static func clock(_ ms: Int64) -> String {
    let seconds = max(0, ms) / 1000
    let mmss = String(format: "%02lld:%02lld", seconds / 60 % 60, seconds % 60)
    return seconds >= 3600 ? "\(seconds / 3600):\(mmss)" : mmss
  }

  static func duration(_ ms: Int64?) -> String {
    guard let ms, ms > 0 else { return "暂无时长" }
    let minutes = ms / 60_000
    if minutes < 1 { return "\(max(1, ms / 1000)) 秒" }
    if minutes < 60 { return "\(minutes) 分钟" }
    let hours = "\(minutes / 60) 小时"
    return minutes % 60 > 0 ? hours + " \(minutes % 60) 分钟" : hours
  }

  static func percent(_ ms: Int64, of total: Int64?) -> String {
    let value = fraction(ms, of: total) * 100
    if value > 0 && value < 0.01 { return "<0.01%" }
    return String(format: "%.2f%%", value)
  }

  static func fraction(_ ms: Int64, of total: Int64?) -> Double {
    guard let total, total > 0 else { return 0 }
    return min(1, max(0, Double(ms) / Double(total)))
  }
}

extension ListeningTime {
  /// The system keyboard and pasted text can contain full-width or other
  /// decimal digits. Avoid treating non-decimal numerals as timer values.
  private static func numericInput(_ input: String) -> String? {
    guard input.utf8.count <= 64 else { return nil }
    var normalized = ""
    for scalar in input.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
      switch scalar {
      case ":", "：": normalized.append(":")
      case ".", "。", "．", "٫": normalized.append(".")
      default:
        guard scalar.properties.generalCategory == .decimalNumber,
          let digit = Character(String(scalar)).wholeNumberValue
        else { return nil }
        normalized += String(digit)
      }
    }
    return normalized
  }

  static func timerCount(_ input: String, maximum: Int) -> Int? {
    guard let text = numericInput(input), let count = Int(text), count > 0, count <= maximum else { return nil }
    return count
  }

  /// Accept seconds, minutes:seconds or hours:minutes:seconds, optionally
  /// with a millisecond fraction. A seek must land inside the selected audio.
  static func destination(_ input: String, within range: ClosedRange<Int64>) -> Int64? {
    guard range.lowerBound >= 0, range.upperBound > range.lowerBound, let text = numericInput(input)
    else { return nil }
    let sections = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...2).contains(sections.count) else { return nil }
    let fields = sections[0].split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(fields.count) else { return nil }
    var seconds: Int64 = 0
    for (index, field) in fields.enumerated() {
      guard field.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int64(field),
        index == 0 || value < 60, seconds <= (Int64.max - value) / 60
      else { return nil }
      seconds = seconds * 60 + value
    }
    var fraction: Int64 = 0
    if sections.count == 2 {
      let digits = sections[1]
      guard (1...3).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
        let value = Int64(digits)
      else { return nil }
      fraction = value * [100, 10, 1][digits.utf8.count - 1]
    }
    let last = range.upperBound - range.lowerBound - 1
    guard fraction <= last, seconds <= (last - fraction) / 1000 else { return nil }
    return range.lowerBound + seconds * 1000 + fraction
  }
}

/// Snapshot the moment the skip editor opens. Truncate the introduction
/// and round the remaining outro up so spoken words at the mark stay intact.
struct SkipSample: Equatable, Sendable {
  let chapter: Chapter
  let elapsed: Int64
  private var intro: Int { Int(elapsed / 1_000) }
  private var outro: Int { Int((chapter.durationMs - elapsed + 999) / 1_000) }
  var introSeconds: Int? { (1...180).contains(intro) ? intro : nil }
  var outroSeconds: Int? { (1...180).contains(outro) ? outro : nil }

  init?(timeline: Timeline, at ms: Int64) {
    guard let chapter = timeline.chapter(at: ms),
      chapter.startMs <= ms, ms < chapter.endMs
    else { return nil }
    self.chapter = chapter
    elapsed = ms - chapter.startMs
  }

  func playsInFull(intro: Int, outro: Int) -> Bool {
    Int64(intro + outro) * 1_000 >= chapter.durationMs
  }
}
