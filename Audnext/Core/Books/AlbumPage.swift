import Foundation
import Observation

/// A route owns one load. Cached metadata may be shown while credentials,
/// progress and chapter access are being checked. It is never a live book.
@MainActor @Observable
final class AlbumPage {
  private(set) var live: BookDetail?
  private(set) var snapshot: AlbumSnapshot?
  private(set) var progress: ReadingProgress?
  private(set) var problem: String?
  private(set) var loading = false
  private(set) var restricted = false
  @ObservationIgnored private var request = ReaderID()

  func invalidate(_ message: String = "这本书的访问权限已变化，请重新加载。") {
    request = ReaderID()
    restricted = true
    live = nil
    snapshot = nil
    progress = nil
    loading = false
    problem = message
  }

  func expire(at now: Date = .now) {
    guard let snapshot, !snapshot.valid(at: now) else { return }
    self.snapshot = nil
    if live == nil, !loading { problem = "详情缓存已过期，请联网刷新。" }
  }

  func load(
    _ id: ReaderID,
    preview: AlbumPreview?,
    library: ReaderLibrary,
    online: Bool,
    hasLocal: Bool = false,
    permissions: (BookDetail) -> Void = { _ in },
    completion: (Completion) -> Void = { _ in }
  ) async {
    let token = ReaderID()
    request = token
    let access = library.restrictions
    let denial = library.deniedBooks[id]
    let changes = library.changes
    let api = library.api
    func current() -> Bool {
      guard !Task.isCancelled, request == token else { return false }
      guard access == library.restrictions, denial == library.deniedBooks[id] else {
        invalidate()
        return false
      }
      return true
    }
    loading = true
    defer { if request == token { loading = false } }
    problem = nil
    expire()
    if !online {
      live = nil
      if !hasLocal, !restricted, snapshot == nil {
        let cached = await library.cache.album(id, matching: preview)
        guard current() else { return }
        snapshot = cached
      }
      if !hasLocal {
        problem = snapshot == nil ? "找不到可用的本机副本或详情缓存，请联网后重试。" : "正在浏览缓存，联网后可刷新详情。"
      }
      return
    }

    async let head = api.book(id, cacheDetails: true)
    async let position = try? api.progress(id)
    async let status = try? api.completion(id)
    if !restricted, live == nil, snapshot == nil {
      let cached = await library.cache.album(id, matching: preview)
      guard current() else { return }
      snapshot = cached
    }
    do {
      let book = try await head
      guard current() else { return }
      restricted = false
      live = book
      snapshot = AlbumSnapshot(book)
      permissions(book)
      if library.changes == changes { library.refreshFavorite(book) }
      // Do not block interaction or delay progress behind a slow completion endpoint.
      loading = false
      let point = await position
      guard current() else { return }
      if let point, point.revision >= (progress?.revision ?? 0) { progress = point }
      let value = await status
      guard current() else { return }
      if let value { completion(value) }
    } catch {
      guard current() else { return }
      if (error as? ReaderError)?.removesPreview == true {
        invalidate(ReaderError.message(error))
        return
      }
      live = nil
      expire()
      problem = snapshot == nil ? ReaderError.message(error) : "未能更新详情，仍可浏览缓存和搜索章节。"
    }
  }

  nonisolated static func introduction(_ raw: String?) async -> String? {
    guard !Task.isCancelled else { return nil }
    return BookDetail.cleanIntroduction(raw)
  }
}
