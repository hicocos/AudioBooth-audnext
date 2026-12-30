import Foundation

/// Lightweight metadata for the destination of a tap. It carries neither
/// access rights nor a playback cursor that could override server progress.
struct AlbumPreview: Hashable, Sendable {
  let id: ReaderID
  let title: String
  let version: ReaderID?
  let cover: Cover?
  let durationMs: Int64?
  let positionMs: Int64?
  let authors: String
  let narrators: String
  let library: ReaderID?

  init(
    id: ReaderID,
    title: String,
    version: ReaderID? = nil,
    cover: Cover? = nil,
    duration: Int64? = nil,
    position: Int64? = nil,
    authors: String = "",
    narrators: String = "",
    library: ReaderID? = nil
  ) {
    self.id = id
    self.title = title
    self.version = version ?? cover?.mediaVersionId
    self.cover = (version == nil || version == cover?.mediaVersionId) && cover?.path != nil ? cover : nil
    let length = duration.flatMap { (1...9_007_199_254_740_991).contains($0) ? $0 : nil }
    durationMs = length
    positionMs = position.flatMap { (0...(length ?? 9_007_199_254_740_991)).contains($0) ? $0 : nil }
    self.authors = authors
    self.narrators = narrators
    self.library = library
  }

  init(_ book: BookSummary) {
    self.init(
      id: book.id,
      title: book.title,
      version: book.mediaVersionId,
      cover: book.cover,
      duration: book.durationMs,
      position: book.card?.progressMs,
      authors: (book.card?.authors ?? book.authors?.map(\.name) ?? []).joined(separator: "、"),
      narrators: book.card?.narrators.joined(separator: "、") ?? ""
    )
  }

  init(_ book: BookDetail, at position: Int64? = nil) {
    self.init(
      id: book.id,
      title: book.title,
      version: book.mediaVersionId,
      cover: book.cover,
      duration: book.durationMs,
      position: position,
      authors: book.author,
      narrators: book.narrator,
      library: book.libraryId
    )
  }

  func matches(_ book: BookDetail) -> Bool {
    id == book.id && (version == nil || version == book.mediaVersionId) && (library == nil || library == book.libraryId)
  }
}

extension HomeResume {
  var preview: AlbumPreview {
    AlbumPreview(id: id, title: title, version: version, cover: cover, duration: duration, position: savedMs)
  }
}

extension LocalTracks {
  /// A card can name the online edition even when the user has never
  /// downloaded a file. Only an explicit local route selects local audio.
  static func useInAlbum(
    online: Bool,
    preferred: ReaderID?,
    choice: Bool?,
    licensed: LocalTracks?
  ) -> Bool {
    guard online else { return true }
    if let choice { return choice }
    guard let preferred else { return false }
    return licensed?.version == preferred
  }
}
