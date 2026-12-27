import Foundation

/// Share the same one-based input conventions for embedded chapters and
/// audio files. An ordinal always refers to the original order on the album.
private enum EpisodeQuery {
  case numbers(IndexSet)
  case title(String)

  init(_ input: String, count: Int) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { self = .numbers(IndexSet(integersIn: 0..<count)); return }
    guard text.utf8.count <= 4096 else { self = .numbers([]); return }
    var normalized = ""
    for character in text {
      switch character {
      case "，", "、", ",", "；", ";": normalized.append(",")
      case "-", "–", "—", "－", "~", "～", "至": normalized.append("-")
      case "第", "集", "章": continue
      default:
        if character.isWhitespace {
          normalized.append(" ")
        } else if let digit = character.wholeNumberValue, digit < 10,
          character.unicodeScalars.allSatisfy({
            CharacterSet.decimalDigits.contains($0)
          })
        {
          normalized.append(String(digit))
        } else {
          self = .title(text)
          return
        }
      }
    }
    guard normalized.contains(where: \.isNumber) else { self = .title(text); return }
    var selected = IndexSet()
    for part in normalized.split(separator: ",", omittingEmptySubsequences: false) {
      let bounds = part.split(separator: "-", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard (1...2).contains(bounds.count), let low = Int(bounds[0]), let high = Int(bounds[bounds.count - 1]),
        low > 0, low <= high, high <= count
      else { self = .numbers([]); return }
      selected.insert(integersIn: (low - 1)..<high)
    }
    self = .numbers(selected)
  }

  func resolve(count: Int, title: (Int) -> String) -> [Int] {
    switch self {
    case .numbers(let set): return Array(set)
    case .title(let text):
      var result: [Int] = []
      for index in 0..<count {
        if index.isMultiple(of: 128), Task.isCancelled { return [] }
        if title(index).localizedStandardContains(text) { result.append(index) }
      }
      return result
    }
  }
}

extension Timeline {
  func matchingTracks(_ text: String) -> [Track] {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return tracks }
    let filter = EpisodeQuery(text, count: tracks.count)
    return filter.resolve(count: tracks.count) { tracks[$0].title }.map { tracks[$0] }
  }

  func matchingChapters(_ text: String, reversed: Bool = false) -> [Int] {
    let filter = EpisodeQuery(text, count: sections.count)
    var visible = filter.resolve(count: sections.count) { sections[$0].title }
    if reversed { visible.reverse() }
    return visible
  }

  /// Large albums get at most 24 navigation shortcuts. Small ones can be
  /// browsed directly without an extra control.
  var chapterGroups: [Range<Int>] {
    guard sections.count > 50 else { return [] }
    let size = 50 * (1 + (sections.count - 1) / 1_200)
    return stride(from: 0, to: sections.count, by: size).map { $0..<min($0 + size, sections.count) }
  }
}

struct ChapterSearch: Equatable, Sendable {
  let term: String
  let reversed: Bool
  var available: Set<Int>? = nil

  func results(in timeline: Timeline) async throws -> [Int] {
    if !term.isEmpty { try await Task.sleep(for: .milliseconds(130)) }
    try Task.checkCancellation()
    let results = timeline.matchingChapters(term, reversed: reversed)
    try Task.checkCancellation()
    guard let available else { return results }
    // Chapter ordinals and file ordinals differ on albums with embedded
    // chapters. Only include a chapter when its actual start is accessible.
    var filtered: [Int] = []
    for (offset, index) in results.enumerated() {
      if offset.isMultiple(of: 128) { try Task.checkCancellation() }
      let time = timeline.sections[index].startMs
      if available.contains(timeline.track(at: time).ordinal) { filtered.append(index) }
    }
    return filtered
  }
}

struct TrackResults: Sendable {
  let tracks: [Track]
  let ids: Set<ReaderID>

  static func matching(
    _ term: String,
    in timeline: Timeline,
    excluding included: Set<ReaderID> = [],
    available: Set<Int>? = nil
  ) async throws -> Self {
    if !term.isEmpty { try await Task.sleep(for: .milliseconds(130)) }
    try Task.checkCancellation()
    var tracks = timeline.matchingTracks(term)
    if let available { tracks = tracks.filter { available.contains($0.ordinal) } }
    try Task.checkCancellation()
    return Self(tracks: tracks, ids: Set(tracks.map(\.id)).subtracting(included))
  }
}

extension BookCollection {
  func existingTracks(in item: ReaderID) -> Set<ReaderID> {
    var result = Set<ReaderID>()
    for entry in items where entry.itemId == item {
      if let source = entry.sourceTrackId { result.insert(source) }
      if let mapped = entry.selection?.track.id { result.insert(mapped) }
    }
    return result
  }
}

extension TrackResults {
  /// Offer at most 50 new entries in album order. The current search,
  /// availability filter and the destination's existing IDs all apply.
  /// An explicit starting point never wraps around to episode one.
  func upcoming(from ordinal: Int, excluding selected: Set<ReaderID>) -> [Track] {
    guard ordinal >= 1 else { return [] }
    var low = 0
    var high = tracks.count
    while low < high {
      let mid = low + (high - low) / 2
      if tracks[mid].ordinal < ordinal { low = mid + 1 } else { high = mid }
    }
    var found: [Track] = []
    for track in tracks.dropFirst(low) where ids.contains(track.id) && !selected.contains(track.id) {
      found.append(track)
      if found.count == 50 { break }
    }
    return found
  }
}

struct TrackReview: Sendable {
  let tracks: [Track]
  let durationMs: Int64
  let bytes: Int64?

  init(timeline: Timeline, selected: Set<ReaderID>, sizes: [ReaderID: Int64]) {
    let entries = timeline.tracks.filter { selected.contains($0.id) }
    tracks = entries
    durationMs = entries.reduce(0) { $0 + $1.durationMs }
    var total: Int64 = 0
    for entry in entries {
      guard let size = sizes[entry.id], size > 0, total <= Int64.max - size else {
        bytes = nil
        return
      }
      total += size
    }
    bytes = entries.isEmpty ? nil : total
  }
}
