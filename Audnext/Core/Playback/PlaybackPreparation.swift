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

  /// Prefer the real media clock as soon as a position is confirmed.
  var preparingCard: AlbumPreview? {
    guard let hint = preparation?.preview, !hasSession, pausedSeek == nil, resumeChoice == nil else { return nil }
    if let book {
      return AlbumPreview(book, at: hint.matches(book) ? hint.positionMs : nil)
    }
    return hint
  }
}
