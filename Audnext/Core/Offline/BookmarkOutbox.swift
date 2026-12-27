import Foundation
import Observation

/// Creation is replayable because the device, point, text and key never
/// change. Editing or deleting a confirmed note still requires its revision.
struct PendingNote: Identifiable, Codable, Equatable, Sendable {
  let id: ReaderID
  let item: ReaderID
  let title: String
  let point: Position
  let text: String
  let created: Date
  var chapter: String? = nil
  var file: String { id.description + ".note.json" }
}

@MainActor @Observable
final class BookmarkOutbox {
  private let api: ReaderAPI
  private let files: DeviceFiles
  var journal: ListeningJournal?
  private let downloads: Downloads
  private(set) var pending: [PendingNote] = []
  private(set) var errors: [ReaderID: String] = [:]
  private(set) var sending = Set<ReaderID>()
  private(set) var damaged = false
  private(set) var revision = 0
  @ObservationIgnored private var task: Task<Void, Never>?
  private var delays: [ReaderID: (task: Task<Void, Never>, serverRequested: Bool)] = [:]
  @ObservationIgnored private var attempts: [ReaderID: Int] = [:]
  @ObservationIgnored private var stopped = false

  init(api: ReaderAPI, files: DeviceFiles, downloads: Downloads) throws {
    self.api = api
    self.files = files
    self.downloads = downloads
    for name in try files.names(ending: ".note.json") {
      do {
        guard let note: PendingNote = try files.load(name), note.file == name else { throw ReaderError.storage }
        pending.append(note)
      } catch { damaged = true }
    }
    pending.sort { $0.created > $1.created }
  }

  @ObservationIgnored private var lastQuick: (point: Position, item: ReaderID, time: ContinuousClock.Instant)?

  // Persist the captured position before the first suspension. A slow request
  // cannot move the bookmark to a different chapter or a newly selected book.
  func quick(book: BookDetail, point: Position, now: ContinuousClock.Instant = .now) throws -> Bool {
    guard !stopped else { throw ReaderError.loginRequired }
    guard let timeline = book.timeline, timeline.contains(point) else { throw ReaderError.mediaChanged }
    if let previous = lastQuick, previous.item == book.id, previous.point.mediaVersionId == point.mediaVersionId,
      previous.point.trackId == point.trackId, previous.time.duration(to: now) < .seconds(2),
      abs(previous.point.bookMs - point.bookMs) < 6_000
    {
      return false
    }
    let name = timeline.chapter(at: point.bookMs)?.title ?? book.title
    let heading = String(name.unicodeScalars.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
    let label = heading.isEmpty ? "收听书签" : heading
    let draft = try enqueue(book: book, point: point, note: label + " · " + ListeningTime.clock(point.bookMs))
    lastQuick = (point, book.id, now)
    if downloads.connected {
      Task { [weak self] in await self?.submit(draft) }
    }
    return true
  }

  func create(book: BookDetail, point: Position, note: String) async throws -> Bool {
    let draft = try enqueue(book: book, point: point, note: note)
    if downloads.connected { await submit(draft) }
    return !pending.contains(draft)
  }

  private func enqueue(book: BookDetail, point: Position, note: String) throws -> PendingNote {
    guard !stopped else { throw ReaderError.loginRequired }
    let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...2048).contains(text.unicodeScalars.count), book.timeline?.contains(point) == true else {
      throw ReaderError.explanation("请确认书签位置和笔记内容。")
    }
    let draft = PendingNote(
      id: ReaderID(),
      item: book.id,
      title: book.title,
      point: point,
      text: text,
      created: Date(),
      chapter: book.timeline?.chapter(at: point.bookMs)?.title
    )
    try files.save(draft, as: draft.file)
    pending.insert(draft, at: 0)
    return draft
  }

  func isWaiting(_ draft: PendingNote) -> Bool {
    delays[draft.id]?.serverRequested == true
  }

  func retry(_ draft: PendingNote) async {
    guard !stopped, downloads.connected, !isWaiting(draft) else { return }
    delays.removeValue(forKey: draft.id)?.task.cancel()
    attempts[draft.id] = nil
    await submit(draft)
  }

  func retry(immediate: Bool = false) {
    guard !stopped, downloads.connected, !pending.isEmpty else { return }
    if immediate {
      for (id, delay) in delays where !delay.serverRequested {
        delays.removeValue(forKey: id)?.task.cancel()
      }
    }
    guard task == nil else { return }
    task = Task { [weak self] in
      guard let self else { return }
      defer { task = nil }
      for draft in pending.reversed() {
        guard !Task.isCancelled, downloads.connected else { return }
        await submit(draft)
      }
    }
  }

  func stop() {
    stopped = true
    task?.cancel()
    for delay in delays.values { delay.task.cancel() }
    delays.removeAll()
  }

  private func backOff(_ draft: PendingNote, after error: ReaderError) {
    guard !stopped, downloads.connected, error.canRetry || error.retryDelay != nil else { return }
    let attempt = attempts[draft.id, default: 0]
    guard attempt < 4 else { return }
    attempts[draft.id] = attempt + 1
    let seconds = error.retryDelay ?? (5 << attempt)
    let task = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      delays[draft.id] = nil
      await submit(draft)
    }
    delays[draft.id] = (task, error.retryDelay != nil)
  }

  func discard(_ draft: PendingNote) throws {
    guard !sending.contains(draft.id) else { return }
    try files.remove(draft.file)
    delays.removeValue(forKey: draft.id)?.task.cancel()
    attempts[draft.id] = nil
    pending.removeAll { $0.id == draft.id }
    errors[draft.id] = nil
  }

  private func submit(_ draft: PendingNote) async {
    guard !stopped, downloads.connected, delays[draft.id] == nil, pending.contains(draft),
      sending.insert(draft.id).inserted
    else { return }
    defer { sending.remove(draft.id) }
    do {
      let saved = try await api.saveBookmark(
        item: draft.item,
        position: draft.point,
        note: draft.text,
        key: draft.id
      )
      guard !stopped else { return }
      guard saved.itemId == draft.item, saved.position == draft.point, saved.note == draft.text else {
        throw ReaderError.invalidResponse
      }
      let timeline = downloads.books[saved.position.mediaVersionId]?.manifest.timeline
      journal?.index(
        [saved],
        item: draft.item,
        title: draft.title,
        timeline: timeline,
        complete: false,
        fallbackChapter: draft.chapter
      )
      let existing = downloads.storedBookmarks(saved.position.mediaVersionId).filter { $0.id != saved.id }
      downloads.cacheBookmarks([saved] + existing, for: saved.position.mediaVersionId)
      try files.remove(draft.file)
      pending.removeAll { $0.id == draft.id }
      errors[draft.id] = nil
      attempts[draft.id] = nil
      revision += 1
    } catch {
      if !Task.isCancelled, !stopped {
        errors[draft.id] = ReaderError.message(error)
        if let failure = error as? ReaderError { backOff(draft, after: failure) }
      }
    }
  }
}
