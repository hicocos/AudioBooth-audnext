import ImageIO
import SwiftUI
@preconcurrency import UIKit

/// Owned by one signed-in reader. No shared disk cache or unauthenticated
/// AsyncImage requests. Identical covers in mini player and lists share work.
@MainActor
final class CoverStore {
  private let api: ReaderAPI
  private let downloads: Downloads
  private let disk: LibraryCache
  private var warming: Task<Void, Never>?
  private let cache = NSCache<NSString, UIImage>()
  private var loading: [String: Task<UIImage, Error>] = [:]

  init(api: ReaderAPI, downloads: Downloads, disk: LibraryCache) {
    self.disk = disk
    self.downloads = downloads
    self.api = api
    cache.totalCostLimit = 40 * 1024 * 1024
    cache.countLimit = 160
  }

  func cached(_ cover: Cover?, size: Int) -> UIImage? {
    guard let cover else { return nil }
    for candidate in [120, 240, 360, 480] where candidate >= size {
      let key = "\(cover.mediaVersionId)/\(cover.resourceId)/\(candidate)"
      if let image = cache.object(forKey: key as NSString) { return image }
    }
    return nil
  }

  /// Smaller images may already be visible on the shelf. Use the best
  /// available one while the full resolution image loads.
  func preview(_ cover: Cover?) -> UIImage? {
    guard let cover else { return nil }
    for candidate in [480, 360, 240, 120] {
      let key = "\(cover.mediaVersionId)/\(cover.resourceId)/\(candidate)"
      if let image = cache.object(forKey: key as NSString) { return image }
    }
    return nil
  }

  func image(_ cover: Cover, size: Int) async throws -> UIImage {
    let prefix = "\(cover.mediaVersionId)/\(cover.resourceId)/"
    for candidate in [120, 240, 360, 480] where candidate >= size {
      let key = prefix + String(candidate)
      if let image = cache.object(forKey: key as NSString) { return image }
      if let flight = loading[key] { return try await flight.value }
    }
    let key = prefix + String(size)
    let task = Task { [api, downloads, disk] in
      if let data = await disk.cover(cover, size: size),
        let image = try? await Self.thumbnail(data, size: size)
      {
        return image
      }
      try Task.checkCancellation()
      let data: Data
      if let saved = await downloads.storedCover(cover) {
        data = saved
      } else {
        data = try await api.cover(cover, size: size)
      }
      try Task.checkCancellation()
      let image = try await Self.thumbnail(data, size: size)
      await disk.store(data, for: cover, size: size)
      return image
    }
    loading[key] = task
    defer { if loading[key] == task { loading[key] = nil } }
    let image = try await task.value
    if !task.isCancelled {
      cache.setObject(image, forKey: key as NSString, cost: size * size * 4)
    }
    return image
  }

  func prefetch(_ items: [Cover], network: NetworkState) {
    warming?.cancel()
    warming = Task(priority: .utility) { [weak self] in
      for cover in items {
        guard !Task.isCancelled, network.unmetered, let self else { return }
        _ = try? await image(cover, size: 360)
      }
    }
  }

  func clear() {
    warming?.cancel()
    for task in loading.values { task.cancel() }
    loading.removeAll()
    cache.removeAllObjects()
  }

  func clearAll() async {
    clear()
    await disk.clear()
  }

  nonisolated static func thumbnail(_ data: Data, size: Int) async throws -> UIImage {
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

extension CoverStore {
  /// Downsample the decoded thumbnail to one pixel; title contrast continues
  /// to come from the system palette, independent of the image.
  func tint(_ cover: Cover?) async -> Color? {
    guard let cover, let image = try? await image(cover, size: 360).cgImage else { return nil }
    var rgba = [UInt8](repeating: 0, count: 4)
    let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
      guard
        let context = CGContext(
          data: bytes.baseAddress,
          width: 1,
          height: 1,
          bitsPerComponent: 8,
          bytesPerRow: 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return false }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return true
    }
    guard drawn && rgba[3] > 0 else { return nil }
    return Color(red: Double(rgba[0]) / 255, green: Double(rgba[1]) / 255, blue: Double(rgba[2]) / 255)
  }
}
