import Foundation

/// Only the last completed sleep timer is kept in this device's private
/// reader directory. No extra bookmark or progress is sent to the server.
struct BedtimeRecord: Equatable, Codable, Sendable {
  static let name = "bedtime.json"
  struct Start: Equatable, Codable, Sendable {
    let item: ReaderID
    let title: String
    let position: Position
    let createdAt: Date
  }
  let start: Start
  let stop: Int64?
  let earlier: [Position]

  init?(start: Start, item: ReaderID, timeline: Timeline, at ms: Int64, heard: [Range<Int64>]) {
    self.start = start
    guard start.item == item, timeline.contains(start.position), ms >= start.position.bookMs else {
      stop = nil
      earlier = []
      return
    }
    guard ms > start.position.bookMs else { return nil }
    stop = min(ms, timeline.durationMs)
    earlier = [5, 10, 15, 30].compactMap { minutes in
      let target = min(ms, timeline.durationMs) - Int64(minutes * 60_000)
      guard target > start.position.bookMs, heard.contains(where: { $0.contains(target) }) else { return nil }
      return timeline.position(at: target)
    }
  }

  var valid: Bool {
    let point = start.position
    guard !start.item.isEmpty, !point.trackId.isEmpty, !point.mediaVersionId.isEmpty, !start.title.isEmpty,
      point.trackMs >= 0, point.trackMs <= point.bookMs, point.bookMs <= 9_007_199_254_740_991
    else { return false }
    guard let stop else { return earlier.isEmpty }
    return stop > point.bookMs && stop <= 9_007_199_254_740_991 && earlier.count <= 4
      && Set(earlier.map(\.bookMs)).count == earlier.count
      && earlier.allSatisfy { entry in
        entry.mediaVersionId == point.mediaVersionId && !entry.trackId.isEmpty && entry.trackMs >= 0
          && entry.trackMs <= entry.bookMs && entry.bookMs > point.bookMs && entry.bookMs < stop
          && [300_000, 600_000, 900_000, 1_800_000].contains(stop - entry.bookMs)
      }
  }
}

extension ReaderPlayer {
  func loadBedtime(from files: DeviceFiles) {
    guard settings?.rememberBedtime == true else { return }
    if let value: BedtimeRecord = try? files.load(BedtimeRecord.name), value.valid { bedtime = value }
  }

  func clearBedtime() {
    bedtime = nil
    if settings?.rememberBedtime != true { sleepOrigin = nil }
    do { try queueFiles?.remove(BedtimeRecord.name) } catch { notice = ReaderError.message(error) }
  }

  func captureStart() {
    sleepOrigin = nil
    guard settings?.rememberBedtime == true, !awaitingPosition, let book, let timeline else { return }
    sleepOrigin = BedtimeRecord.Start(
      item: book.id,
      title: String(book.title.prefix(256)),
      position: timeline.position(at: displayedMs),
      createdAt: Date()
    )
  }

  // A gap in a non-sequential list, a seek, or a skipped intro is not
  // listening. Keep only the ranges actually played during this timer in
  // memory. Only the four optional replay points go into the saved record.
  func rememberBedtimeSegment(_ segment: Range<Int64>) {
    guard let start = sleepOrigin, start.item == book?.id,
      start.position.mediaVersionId == timeline?.mediaVersionId, !segment.isEmpty
    else { return }
    if let last = bedtimeHeard.last, last.upperBound >= segment.lowerBound, last.lowerBound <= segment.upperBound {
      bedtimeHeard[bedtimeHeard.count - 1] =
        min(last.lowerBound, segment.lowerBound)..<max(last.upperBound, segment.upperBound)
    } else {
      bedtimeHeard.append(segment)
    }
  }

  func finishBedtime() {
    defer { sleepOrigin = nil }
    guard sleep != nil, settings?.rememberBedtime == true, let start = sleepOrigin, let book, let timeline,
      let record = BedtimeRecord(start: start, item: book.id, timeline: timeline, at: positionMs, heard: bedtimeHeard),
      record.valid
    else { return }
    do {
      try queueFiles?.save(record, as: BedtimeRecord.name)
      bedtime = record
    } catch { notice = "未能保存睡前位置。" }
  }
}

extension ReaderPlayer {
  func setSleep(minutes: Int) {
    cancelSleep()
    guard (1...720).contains(minutes) else { return }
    captureStart()
    if minutes <= 360 { settings?.lastTimerMinutes = minutes }
    scheduleSleep(until: .now.advanced(by: .seconds(minutes * 60)))
  }

  private func scheduleSleep(until end: ContinuousClock.Instant) {
    sleepTask?.cancel()
    sleepDeadline = end
    sleep = .until(Date().addingTimeInterval(remainingSeconds() ?? 0))
    updateSleepGain()
    sleepTask = Task { [weak self] in
      do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
      guard let self, sleepDeadline == end, !Task.isCancelled else { return }
      timerExpired()
    }
  }

  // Elapsed time is independent of the timezone, wall-clock corrections
  // and app suspension. Minutes continue to elapse while paused.
  func remainingSeconds(now: ContinuousClock.Instant = .now) -> Double? {
    guard let sleepDeadline else { return nil }
    let parts = now.duration(to: sleepDeadline).components
    return max(0, Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
  }

  func extendSleep(minutes: Int) {
    guard case .until = sleep, let sleepDeadline, (1...60).contains(minutes) else { return }
    let new = sleepDeadline.advanced(by: .seconds(minutes * 60))
    guard ContinuousClock.now.duration(to: new) <= .seconds(12 * 3600) else {
      notice = "定时最长 12 小时。"
      return
    }
    scheduleSleep(until: new)
  }

  var extendedChapterPlan: SleepPlan? {
    switch sleep {
    case .chapter(let end):
      guard let timeline, end < range.upperBound else { return nil }
      let nextEnd = timeline.sections.first { $0.endMs > end }?.endMs ?? range.upperBound
      return .chapter(min(nextEnd, range.upperBound))
    case .episodes(let count):
      return count > 0 && count < availableEpisodes ? .episodes(count + 1) : nil
    default: return nil
    }
  }

  func extendSleepByOne() {
    guard let next = extendedChapterPlan else { return }
    sleep = next
    updateSleepGain()
  }

  private var availableEpisodes: Int {
    moreFavorites ? 99 : 1 + queue.prefix(98).prefix { $0.selection != nil }.count
  }

  var sleepChapterLimit: Int {
    guard !awaitingPosition, let timeline else { return 0 }
    if current?.selection != nil { return availableEpisodes }
    let first = timeline.chapterIndex(at: positionMs) ?? timeline.sections.firstIndex { $0.startMs > positionMs }
    return first.map { min(99, timeline.sections.count - $0) } ?? 0
  }

  func setSleep(chapters count: Int) {
    cancelSleep()
    guard let timeline, count > 0 else { return }
    captureStart()
    loop = nil
    if current?.selection != nil {
      sleep = .episodes(min(count, availableEpisodes))
    } else {
      let first = timeline.chapterIndex(at: positionMs) ?? timeline.sections.firstIndex { $0.startMs > positionMs }
      guard let first else { return }
      let index = first + min(count, 99, timeline.sections.count - first) - 1
      sleep = .chapter(min(range.upperBound, timeline.sections[index].endMs))
    }
    updateSleepGain()
  }

  func timerExpired() {
    guard case .until = sleep else { return }
    sleepTask?.cancel()
    sleepTask = nil
    sleepDeadline = nil
    loop = nil
    if finishChapter, wantsPlayback, !awaitingPosition, let chapter, positionMs < min(chapter.endMs, range.upperBound) {
      sleep = current?.selection == nil ? .chapter(min(chapter.endMs, range.upperBound)) : .episodes(1)
      updateSleepGain()
      notice = "定时已到，本集结束后暂停。"
    } else {
      endSleep()
    }
  }

  func cancelSleep() {
    sleepTask?.cancel()
    sleepTask = nil
    sleepDeadline = nil
    sleepOrigin = nil
    sleep = nil
    updateSleepGain()
  }

  func endSleep() {
    if case .chapter = sleep { resumeAtChapter = true }
    if case .episodes = sleep { resumeAtChapter = true }
    if resumeAtChapter { clearOutput() }
    pause()
    finishBedtime()
    cancelSleep()
    notice = "定时已结束，已暂停播放。"
  }

  func sleepGain(now: ContinuousClock.Instant = .now) -> Float {
    guard let duration = settings?.fadeSeconds, duration > 0, let sleep else { return 1 }
    let remaining: Double
    switch sleep {
    case .until:
      guard !finishChapter, let seconds = remainingSeconds(now: now) else { return 1 }
      remaining = seconds
    case .chapter, .episodes:
      let boundary: Int64
      if case .chapter(let end) = sleep {
        boundary = end
      } else if case .episodes(1) = sleep {
        boundary = range.upperBound
      } else {
        return 1
      }
      var audibleEnd = boundary
      if let skip, let section = timeline?.chapter(at: boundary - 1), section.endMs == boundary {
        let cutoff = skip.audibleRange(of: section).upperBound
        if positionMs < cutoff { audibleEnd = cutoff }
      }
      remaining = Double(audibleEnd - positionMs) / (1_000 * max(0.5, speed))
    }
    return Float(max(0, min(1, remaining / Double(duration))))
  }

  func updateSleepGain() {
    let gain = sleepGain()
    if gain != lastGain {
      lastGain = gain
      output.setGain(gain)
    }
  }
}
