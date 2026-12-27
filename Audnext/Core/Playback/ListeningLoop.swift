import Foundation

/// Whole-book times. Scope also distinguishes consecutive visits to the same
/// episode, so a panel left open cannot apply its points to a new sequence.
struct RepeatScope: Equatable, Sendable {
  let member: CollectionMember
  let sequence: ReaderID
  let version: ReaderID
  let bounds: ClosedRange<Int64>
}

struct ListeningLoop: Equatable, Sendable {
  static let minimum: Int64 = 2_000
  static let counts = [2, 3, 5, 10, 0]
  let start: Int64
  let end: Int64
  let count: Int
  private(set) var pass: Int = 1

  init?(start: Int64, end: Int64, count: Int, in bounds: ClosedRange<Int64>) {
    guard start >= 0, end > start, end - start >= Self.minimum, bounds.contains(start), bounds.contains(end),
      Self.counts.contains(count)
    else { return nil }
    self.start = start
    self.end = end
    self.count = count
  }

  var repeats: Bool { count == 0 || pass < count }

  var next: Self? {
    guard repeats else { return nil }
    var updated = self
    updated.pass = pass == .max ? 1 : pass + 1
    return updated
  }

  var label: String { count == 0 ? "第 \(pass) 遍" : "第 \(pass) / \(count) 遍" }
}

extension ReaderPlayer {
  var repeatScope: RepeatScope? {
    guard let current, let timeline, hasSession, !opening, outputId != nil,
      range.upperBound - range.lowerBound >= ListeningLoop.minimum
    else { return nil }
    return RepeatScope(member: current.id, sequence: sequenceID, version: timeline.mediaVersionId, bounds: range)
  }

  func startLoop(from start: Int64, to end: Int64, count: Int, for scope: RepeatScope) throws {
    guard repeatScope == scope else { throw ReaderError.explanation("正在切换音频，请重新选择复听片段。") }
    guard let choice = ListeningLoop(start: start, end: end, count: count, in: scope.bounds) else {
      throw ReaderError.explanation("请在当前音频范围内选择至少 2 秒的片段。")
    }
    if case .chapter = sleep { cancelSleep() }
    if case .episodes = sleep { cancelSleep() }
    loop = choice
    seek(start)
    if !wantsPlayback { resume() }
  }

  // End a chapter timer at the media clock, even in the middle of a long
  // file while the main thread is busy. Also bound legacy HLS windows that
  // can extend beyond a single selected track.
  var playbackBoundary: Int64? {
    guard let slice else { return nil }
    var end = range.upperBound
    if let loop, loop.repeats { end = min(end, loop.end) }
    if case .chapter(let stop) = sleep { end = min(end, stop) }
    return end > slice.originMs && end < slice.endMs ? end : nil
  }

  func updatePlaybackBoundary() {
    guard let slice, outputId != nil else { return }
    output.limitPlayback(to: playbackBoundary.map { $0 - slice.originMs })
  }
}
