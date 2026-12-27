import ImageIO
@preconcurrency import UIKit

/// Owned by one signed-in reader. No shared disk cache or unauthenticated
/// AsyncImage requests. Identical covers in mini player and lists share work.
@MainActor
final class CoverStore {
  private let api: ReaderAPI
  private let downloads: Downloads
  private let cache = NSCache<NSString, UIImage>()
  private var loading: [String: Task<UIImage, Error>] = [:]

  init(api: ReaderAPI, downloads: Downloads) {
    self.downloads = downloads
    self.api = api
    cache.totalCostLimit = 40 * 1024 * 1024
    cache.countLimit = 160
  }

  func image(_ cover: Cover, size: Int) async throws -> UIImage {
    let key = "\(cover.mediaVersionId)/\(cover.resourceId)/\(size)"
    if let image = cache.object(forKey: key as NSString) { return image }
    if let flight = loading[key] { return try await flight.value }
    let task = Task { [api, downloads] in
      let data: Data
      if let saved = downloads.storedCover(cover) {
        data = saved
      } else {
        data = try await api.cover(cover, size: size)
      }
      try Task.checkCancellation()
      return try await Self.thumbnail(data, size: size)
    }
    loading[key] = task
    defer { loading[key] = nil }
    let image = try await task.value
    if !task.isCancelled {
      cache.setObject(image, forKey: key as NSString, cost: size * size * 4)
    }
    return image
  }

  func clear() {
    for task in loading.values { task.cancel() }
    loading.removeAll()
    cache.removeAllObjects()
  }

  private nonisolated static func thumbnail(_ data: Data, size: Int) async throws -> UIImage {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: size,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw ReaderError.invalidResponse }
    return UIImage(cgImage: thumbnail)
  }
}
