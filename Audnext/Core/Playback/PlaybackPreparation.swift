import Foundation

/// Visible only until the audio engine confirms the first audible output.
/// No value on this card is ever sent as the start position of a session.
struct PlaybackPreparation: Identifiable, Sendable {
  let id = ReaderID()
  let preview: AlbumPreview
  let previous: SavedPlaybackQueue?

  init(_ entry: PlayRequest, card: AlbumPreview?, previous: SavedPlaybackQueue?) {
    self.previous = previous
    let version = entry.download ?? entry.selection?.version ?? entry.position?.mediaVersionId
    let source = card.flatMap { hint in
      hint.id == entry.itemId && (version == nil || hint.version == nil || version == hint.version) ? hint : nil
    }
    preview = AlbumPreview(
      id: entry.itemId,
      title: source?.title ?? entry.title,
      version: version ?? source?.version,
      cover: source?.cover,
      duration: source?.durationMs,
      position: entry.position?.bookMs ?? entry.selection?.track.offsetMs ?? source?.positionMs,
      authors: source?.authors ?? "",
      narrators: source?.narrators ?? "",
      library: source?.library
    )
  }
}

extension ReaderPlayer {
  var displayedCover: Cover? {
    if let book { return book.cover }
    return preparation?.preview.cover
  }

  var displayedTitle: String { book?.title ?? preparation?.preview.title ?? current?.title ?? "" }

  /// The directory can arrive before the playback session. Until its
  /// starting point arrives, neither the preview nor positionMs is a clock
  /// for relative controls, bookmarks or the current chapter.
  var awaitingPosition: Bool { preparation != nil && !hasSession && pausedSeek == nil }

  func tracksPosition(in album: BookDetail) -> Bool {
    guard !awaitingPosition, resumeChoice == nil, let version = album.mediaVersionId,
      current?.itemId == album.id, book?.id == album.id, timeline?.mediaVersionId == version
    else { return false }
    if case .failed = state { return pausedSeek != nil }
    return true
  }

  /// Prefer the real media clock as soon as a position is confirmed.
  var preparingCard: AlbumPreview? {
    guard awaitingPosition, let hint = preparation?.preview, resumeChoice == nil else { return nil }
    if let book {
      return AlbumPreview(book, at: hint.matches(book) ? hint.positionMs : nil)
    }
    return hint
  }
}
