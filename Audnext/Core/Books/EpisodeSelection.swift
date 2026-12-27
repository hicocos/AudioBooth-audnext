import Foundation

extension Timeline {
  /// A comma-separated set of one-based episode numbers and inclusive ranges.
  /// Resolve ordinals against this immutable edition before editing a list.
  func trackIds(from input: String) throws -> Set<ReaderID> {
    let normalized =
      input
      .replacingOccurrences(of: "，", with: ",")
      .replacingOccurrences(of: "、", with: ",")
      .replacingOccurrences(of: "–", with: "-")
      .replacingOccurrences(of: "—", with: "-")
    let invalid = ReaderError.explanation("请填写 1 至 \(tracks.count) 之间的集数，例如 1,5-12。")
    guard normalized.count <= 1024 else { throw invalid }
    var selected = IndexSet()
    for segment in normalized.split(separator: ",", omittingEmptySubsequences: false) {
      let range = segment.split(separator: "-", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      guard (1...2).contains(range.count), let lower = Int(range[0]), let upper = Int(range[range.count - 1]),
        lower > 0, lower <= upper, upper <= tracks.count
      else { throw invalid }
      selected.insert(integersIn: (lower - 1)..<upper)
    }
    return Set(selected.map { tracks[$0].id })
  }
}

extension Timeline {
  /// Numeric input denotes ordinals. A title such as "天涯 1" remains a
  /// text search. Filtering does not mutate the selection outside its result.
  func matchingTracks(_ text: String) -> [Track] {
    let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if word.isEmpty { return tracks }
    if word.allSatisfy({ $0.isNumber || $0.isWhitespace || ",，、-–—".contains($0) }) {
      guard let ids = try? trackIds(from: word) else { return [] }
      return tracks.filter { ids.contains($0.id) }
    }
    return tracks.filter { $0.title.localizedStandardContains(word) }
  }
}
