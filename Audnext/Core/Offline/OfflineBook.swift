import Foundation

struct OfflineBook: Identifiable, Codable, Sendable {
  enum Status: String, Codable, Sendable { case incomplete, ready, revoked, changed, damaged }
  static let suffix = ".download.json"
  var book: BookDetail
  var manifest: DownloadManifest
  var checkedAt: Date
  var status: Status
  var downloaded: Int64
  let total: Int64
  var completionRevision: Int64?
  var sync: PlaybackLease?
  var skip: SkipSettings?
  var addedAt: Date?
  var selection: DownloadSelection?
  var transferId: ReaderID?
  var added: Date { addedAt ?? checkedAt }
  var id: ReaderID { manifest.mediaVersionId }
  var file: String { id.description + Self.suffix }
  var coverFile: String { id.description + ".thumbnail.json" }
  var marksFile: String { id.description + ".bookmarks.json" }
  var resumeFile: String { id.description + ".resume.json" }
  var expires: Date { min(manifest.offlineValidUntil, checkedAt.addingTimeInterval(30 * 86400)) }
  var valid: Bool {
    hasLocalAudio && book.permissions.download && book.canPlay
      && expires > Date() && checkedAt.timeIntervalSinceNow < 300
  }

  var needsAttention: Bool {
    if status == .incomplete && !hasLocalAudio { return false }
    return !valid
  }

  func needsCheck(now: Date = Date()) -> Bool {
    hasLocalAudio && (!valid || expires.timeIntervalSince(now) <= 3 * 86_400)
  }

  func authorize() throws {
    switch status {
    case .ready: break
    case .changed: throw ReaderError.mediaChanged
    case .revoked: throw ReaderError.downloadDenied
    case .incomplete where hasLocalAudio: break
    case .incomplete, .damaged: throw ReaderError.damagedAudio
    }
    guard book.permissions.download, book.canPlay else { throw ReaderError.downloadDenied }
    guard hasLocalAudio else { throw ReaderError.damagedAudio }
    guard valid else { throw ReaderError.offlineExpired }
  }

  func validate(device: ReaderID) throws {
    try selection?.validate(manifest, downloaded: downloaded, complete: status == .ready)
    guard try manifest.validate(for: book) == total, downloaded >= 0, downloaded <= targetBytes,
      status != .ready || downloaded == targetBytes, skip == nil || skip?.itemId == book.id
    else {
      throw ReaderError.invalidResponse
    }
    if let sync {
      guard sync.mediaVersionId == id, sync.deviceId == device, sync.itemId == book.id,
        manifest.timeline.contains(sync.startPosition)
      else { throw ReaderError.invalidResponse }
    }
  }

  var label: String {
    switch status {
    case .incomplete where needsAttention: "已暂停 · 许可已过期"
    case .incomplete where hasLocalAudio: "已暂停 · 部分可听"
    case .incomplete: "已暂停"
    case .ready: valid ? (selection == nil ? "已下载" : "已下载 \(requestedCount) 集") : "许可已过期"
    case .revoked: "下载权限已失效"
    case .changed: "音频版本已更新"
    case .damaged: "需要修复"
    }
  }
}

struct LocalResume: Codable, Sendable {
  let position: Position
  let updatedAt: Date
  let localOnly: Bool
}

struct OfflineStart: Sendable {
  let version: ReaderID
  let book: BookDetail
  let position: Position
  let sync: PlaybackLease?
  let skip: SkipSettings?
  let expires: Date
}

/// A local-only position has no server branch on which to resolve a normal
/// sync conflict. Ask before attaching it to a newly authorized session.
struct OfflineResumeChoice: Error, Equatable, Sendable {
  let item: ReaderID
  let local: Position
  let remote: Position
  let revision: Int64

  struct Decision: Sendable {
    let choice: OfflineResumeChoice
    let useLocal: Bool
  }
}
