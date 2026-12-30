import Foundation
import Testing

@testable import AudnextCore

@Test func anOnlineVersionIsNotEvidenceOfADownload() throws {
  let version = ReaderID()
  let local = LocalTracks(version: version, available: [1, 4])
  #expect(!LocalTracks.useInAlbum(online: true, preferred: version, choice: nil, licensed: nil))
  #expect(!LocalTracks.useInAlbum(online: true, preferred: nil, choice: nil, licensed: local))
  #expect(!LocalTracks.useInAlbum(online: true, preferred: ReaderID(), choice: nil, licensed: local))
  #expect(LocalTracks.useInAlbum(online: true, preferred: version, choice: nil, licensed: local))
  #expect(!LocalTracks.useInAlbum(online: true, preferred: version, choice: false, licensed: local))
  #expect(LocalTracks.useInAlbum(online: false, preferred: nil, choice: false, licensed: local))
  #expect(LocalTracks.useInAlbum(online: true, preferred: nil, choice: true, licensed: local))
}

@Test func previewKeepsTheCardSeparateFromRightsAndExactPlaybackTime() throws {
  let edition = Edition()
  let book = try Wire.decode(BookDetail.self, from: edition.detail)
  let preview = AlbumPreview(book, at: 12_123)
  #expect(preview.matches(book) && preview.positionMs == 12_123)
  #expect(!preview.matches(try Wire.decode(BookDetail.self, from: Edition().detail)))
  let unrelated = try #require(Cover(path: "/api/v1/media/\(ReaderID())/covers/\(ReaderID())"))
  let card = AlbumPreview(
    id: book.id,
    title: book.title,
    version: ReaderID(),
    cover: unrelated,
    duration: 45_001,
    position: 59_500
  )
  #expect(card.cover == nil && card.positionMs == nil && !card.matches(book))
  let wrongLibrary = AlbumPreview(id: book.id, title: book.title, version: book.mediaVersionId, library: ReaderID())
  #expect(!wrongLibrary.matches(book))
  #expect(try PlayRequest(book.id, title: book.title).start(in: book.checkedTimeline()) == nil)
}
