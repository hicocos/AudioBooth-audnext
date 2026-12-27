import Foundation
import Observation

enum DownloadSort: String, CaseIterable, Sendable {
  case recent, size, expiry, title

  var label: String {
    switch self {
    case .recent: "最近添加"
    case .size: "占用空间"
    case .expiry: "即将到期"
    case .title: "书名"
    }
  }

  func precedes(_ a: OfflineBook, _ b: OfflineBook) -> Bool {
    switch self {
    case .size where a.downloaded != b.downloaded: return a.downloaded > b.downloaded
    case .expiry:
      let left = a.status == .ready ? a.expires : .distantFuture
      let right = b.status == .ready ? b.expires : .distantFuture
      if left != right { return left < right }
    case .recent where a.added != b.added: return a.added > b.added
    default: break
    }
    let order = a.book.title.localizedStandardCompare(b.book.title)
    if order != .orderedSame { return order == .orderedAscending }
    return a.id.description < b.id.description
  }
}

extension Sequence where Element == OfflineBook {
  var downloadedBytes: Int64 {
    reduce(0) { sum, copy in
      sum <= Int64.max - copy.downloaded ? sum + copy.downloaded : Int64.max
    }
  }
}

/// Work against the versions selected at confirmation. A transfer or a
/// playback action can start while a preceding item is still being checked.
@MainActor @Observable
final class DownloadBatch {
  enum Mode: String, Identifiable {
    case check, remove
    var id: String { rawValue }
    var title: String { self == .check ? "复核离线许可" : "整理下载空间" }

    @MainActor func eligible(_ copy: OfflineBook, downloads: Downloads, player: ReaderPlayer) -> Bool {
      guard downloads.active != copy.id, !downloads.waiting.contains(copy.id), !downloads.busy.contains(copy.id)
      else { return false }
      switch self {
      case .check: return copy.hasLocalAudio || copy.status == .revoked || copy.status == .changed
      case .remove: return player.current?.itemId != copy.book.id
      }
    }
  }

  struct Issue: Identifiable {
    let id: ReaderID
    let title: String
    let message: String
  }

  private(set) var total = 0
  private(set) var handled = 0
  private(set) var succeeded = 0
  private(set) var bytes: Int64 = 0
  private(set) var current: String?
  private(set) var issues: [Issue] = []
  private(set) var running = false
  private(set) var stopping = false
  func stop() { stopping = true }

  func run(_ mode: Mode, copies: [OfflineBook], downloads: Downloads, player: ReaderPlayer) async {
    guard total == 0, !running, !copies.isEmpty else { return }
    running = true
    total = copies.count
    defer {
      running = false
      current = nil
    }
    for target in copies {
      guard !Task.isCancelled, !stopping else { return }
      current = target.book.title
      defer { handled += 1 }
      do {
        guard let copy = downloads.books[target.id], copy.book.id == target.book.id,
          copy.checkedAt == target.checkedAt, copy.added == target.added, copy.status == target.status,
          copy.downloaded == target.downloaded, copy.selection == target.selection,
          mode.eligible(copy, downloads: downloads, player: player)
        else { throw ReaderError.explanation("记录已变化或正在使用，已跳过。") }
        switch mode {
        case .check:
          guard downloads.connected else { throw ReaderError.network }
          try await downloads.renew(copy.id, reserve: false)
          guard downloads.books[copy.id]?.valid == true else { throw ReaderError.offlineExpired }
        case .remove:
          try await downloads.remove(copy.id)
          guard downloads.books[copy.id] == nil else { throw ReaderError.storage }
          player.removeDownloadedEntries(copy.id)
          bytes = bytes <= Int64.max - copy.downloaded ? bytes + copy.downloaded : Int64.max
        }
        succeeded += 1
      } catch is CancellationError {
        return
      } catch {
        issues.append(Issue(id: target.id, title: target.book.title, message: ReaderError.message(error)))
        if let failure = error as? ReaderError,
          failure.retryDelay != nil || failure == .network || failure == .loginRequired
        {
          return
        }
      }
      await Task.yield()
    }
  }
}
