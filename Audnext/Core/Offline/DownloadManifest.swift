import Foundation

struct ByteRange: Sendable {
  static let maximum = 512 * 1024
  let start: Int64
  let end: Int64
  let total: Int64
  let etag: String
  let wifiOnly: Bool

  init(file: DownloadFile, offset: Int64, wifiOnly: Bool = false) throws {
    self.wifiOnly = wifiOnly
    guard offset >= 0, offset < file.lengthBytes else { throw ReaderError.invalidResponse }
    start = offset
    total = file.lengthBytes
    end = offset + min(Int64(Self.maximum), total - offset) - 1
    etag = file.etag
  }

  func verified(_ response: Response) throws -> Data {
    let length = end - start + 1
    switch response.status {
    case 206:
      guard response.contentRange == "bytes \(start)-\(end)/\(total)" else { throw ReaderError.mediaChanged }
    case 200:
      guard start == 0, length == total else { throw ReaderError.mediaChanged }
    case 416: throw ReaderError.mediaChanged
    default:
      _ = try response.check(206)
      throw ReaderError.invalidResponse
    }
    guard response.etag == etag, response.data.count == length else { throw ReaderError.mediaChanged }
    return response.data
  }
}

struct DownloadFile: Codable, Sendable, Equatable {
  let resourceId: ReaderID
  let trackIds: [ReaderID]
  let url: String
  let contentType: String
  let lengthBytes: Int64
  let etag: String
  let sha256: String

  var suffix: String? {
    switch contentType.lowercased() {
    case "audio/mpeg", "audio/mp3": "mp3"
    case "audio/mp4", "audio/x-m4a", "audio/m4a": "m4a"
    case "audio/wav", "audio/x-wav", "audio/wave": "wav"
    case "audio/flac", "audio/x-flac": "flac"
    case "audio/aac": "aac"
    case "audio/aiff", "audio/x-aiff": "aiff"
    case "audio/x-caf": "caf"
    default: nil
    }
  }

  func path(_ version: ReaderID) throws -> String {
    let relative = "media/\(version)/downloads/\(resourceId)"
    func hex(_ text: String) -> Bool {
      text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    guard !version.isEmpty, !resourceId.isEmpty, suffix != nil,
      url == "/api/v1/" + relative, (1...9_007_199_254_740_991).contains(lengthBytes),
      hex(sha256), etag.first == "\"", etag.last == "\"", hex(String(etag.dropFirst().dropLast()))
    else { throw ReaderError.invalidResponse }
    return relative
  }
}

struct DownloadManifest: Codable, Sendable {
  let itemId: ReaderID
  let mediaVersionId: ReaderID
  let timeline: Timeline
  let offlineValidUntil: Date
  let files: [DownloadFile]

  func validate(for book: BookDetail) throws -> Int64 {
    guard book.permissions.download, book.canPlay else { throw ReaderError.downloadDenied }
    guard itemId == book.id, !itemId.isEmpty, mediaVersionId == book.mediaVersionId,
      timeline == book.timeline, files.count == timeline.tracks.count
    else { throw ReaderError.mediaChanged }
    var total: Int64 = 0
    var seen = Set<ReaderID>()
    for (entry, track) in zip(files, timeline.tracks) {
      _ = try entry.path(mediaVersionId)
      guard seen.insert(entry.resourceId).inserted, entry.trackIds == [track.id],
        total <= Int64.max - entry.lengthBytes
      else { throw ReaderError.invalidResponse }
      total += entry.lengthBytes
    }
    return total
  }

  func compatible(with previous: Self) -> Bool {
    guard itemId == previous.itemId, timeline == previous.timeline,
      mediaVersionId == previous.mediaVersionId, files.count == previous.files.count
    else { return false }
    // Validators may rotate without changing the snapshot. An immutable
    // byte identity is required to reuse either a partial or completed file.
    return zip(files, previous.files).allSatisfy { new, old in
      new.trackIds == old.trackIds && new.resourceId == old.resourceId && new.sha256 == old.sha256
        && new.lengthBytes == old.lengthBytes && new.url == old.url && new.contentType == old.contentType
    }
  }
}

extension ReaderAPI {
  func downloadManifest(for book: BookDetail) async throws -> DownloadManifest {
    guard book.permissions.download, book.canPlay, let version = book.mediaVersionId else {
      throw ReaderError.downloadDenied
    }
    let manifest: DownloadManifest = try await get("items/\(book.id)/media-versions/\(version)/download")
    _ = try manifest.validate(for: book)
    guard manifest.offlineValidUntil > Date() else { throw ReaderError.offlineExpired }
    return manifest
  }

  func chunk(_ file: DownloadFile, version: ReaderID, offset: Int64, wifiOnly: Bool = false) async throws -> Data {
    let range = try ByteRange(file: file, offset: offset, wifiOnly: wifiOnly)
    let request = try Request(.get, file.path(version), status: 206, range: range)
    return try range.verified(await response(request))
  }

  func releaseDownload(_ version: ReaderID) async throws {
    try await perform(Request(.delete, "me/downloads/\(version)", status: 204))
  }
}
