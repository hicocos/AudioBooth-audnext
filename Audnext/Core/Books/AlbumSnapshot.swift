import Foundation

/// Display-only metadata. Rebuild a read-only book on both write and read:
/// a stale or edited file must never enable playback, download or favorites.
struct AlbumSnapshot: Codable, Sendable {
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

  func valid(at date: Date) -> Bool { (0..<(12 * 3_600)).contains(date.timeIntervalSince(savedAt)) }
}
