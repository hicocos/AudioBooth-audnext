import Foundation

/// Display-only metadata. Rebuild a read-only book on both write and read:
/// a stale or edited file must never enable playback, download or favorites.
struct AlbumSnapshot: Codable, Sendable {
  static let lifetime: TimeInterval = 12 * 3_600
  let savedAt: Date
  let book: BookDetail
  var rowCount: Int { (book.timeline?.tracks.count ?? 0) + (book.timeline?.chapters.count ?? 0) }

  init?(_ source: BookDetail, now: Date = .now) {
    guard !source.id.isEmpty, !source.title.isEmpty else { return nil }
    if let timeline = source.timeline {
      guard timeline.mediaVersionId == source.mediaVersionId, timeline.durationMs == source.durationMs else {
        return nil
      }
    }
    savedAt = now
    book = BookDetail(
      itemId: source.id,
      libraryId: source.libraryId,
      bibliography: source.bibliography,
      title: source.title,
      availability: "preview",
      mediaVersionId: source.mediaVersionId,
      durationMs: source.durationMs,
      cover: AlbumPreview(source).cover,
      authors: source.authors,
      narrators: source.narrators,
      series: source.series,
      tags: source.tags,
      description: source.description,
      favorite: false,
      permissions: .init(play: false, download: false),
      timeline: source.timeline
    )
  }

  func valid(at date: Date) -> Bool { (0..<Self.lifetime).contains(date.timeIntervalSince(savedAt)) }
}

/// The offline browser retains only small cards. The detail is read and
/// checked again on entry, including its timestamp and exact edition.
struct CachedAlbum: Identifiable, Sendable {
  let preview: AlbumPreview
  let savedAt: Date
  var expiresAt: Date { savedAt.addingTimeInterval(AlbumSnapshot.lifetime) }
  var id: ReaderID { preview.id }
  func valid(at date: Date) -> Bool { savedAt <= date && date < expiresAt }

  /// Decode the card directly from the existing snapshot. A list never
  /// needs to allocate the thousands of tracks and chapters in each book.
  /// Opening one still goes through the complete Timeline validation.
  static func read(_ data: Data) throws -> Self {
    struct Edition: Decodable {
      let mediaVersionId: ReaderID
      let durationMs: Int64
    }
    struct Metadata: Decodable {
      let itemId: ReaderID
      let libraryId: ReaderID?
      let title: String
      let mediaVersionId: ReaderID?
      let durationMs: Int64?
      let cover: Cover?
      let authors: [NamedEntity]
      let narrators: [NamedEntity]
      let timeline: Edition?
    }
    struct Record: Decodable {
      let savedAt: Date
      let book: Metadata
    }
    let record = try Wire.decode(Record.self, from: data)
    let book = record.book
    guard !book.itemId.isEmpty, !book.title.isEmpty else { throw ReaderError.invalidResponse }
    if let timeline = book.timeline {
      guard book.mediaVersionId == timeline.mediaVersionId, book.durationMs == timeline.durationMs else {
        throw ReaderError.invalidResponse
      }
    }
    let preview = AlbumPreview(
      id: book.itemId,
      title: book.title,
      version: book.mediaVersionId,
      cover: book.cover,
      duration: book.durationMs,
      authors: book.authors.map(\.name).joined(separator: "、"),
      narrators: book.narrators.map(\.name).joined(separator: "、"),
      library: book.libraryId
    )
    return Self(preview: preview, savedAt: record.savedAt)
  }

  func matches(_ query: String, library: ReaderID?, excluding: Set<ReaderID>, now: Date = .now) -> Bool {
    guard !excluding.contains(id), valid(at: now), library == nil || preview.library == library else { return false }
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return term.isEmpty
      || [preview.title, preview.authors, preview.narrators].contains {
        $0.localizedStandardContains(term)
      }
  }
}
