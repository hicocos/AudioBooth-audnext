import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

#if canImport(CryptoKit)
import CryptoKit
#else
import CSHA
#endif

/// Only the transfer actor writes or promotes media. Never expose a .part
/// file to AVFoundation, including after a forced quit or permission failure.
actor AudioFiles {
  private let root: URL
  private let manager = FileManager.default

  // This cache lives only in this reader's transfer actor. The filename
  // already contains the version, resource and expected SHA-256. Replacing
  // a file, a same-length edit or an mtime reset changes this identity.
  private struct FileStamp: Equatable {
    let device: UInt64
    let inode: UInt64
    let length: Int64
    let written: Int64
    let writtenNanos: Int64
    let changed: Int64
    let changedNanos: Int64

    init(_ url: URL) throws {
      var info = stat()
      let failure = url.withUnsafeFileSystemRepresentation { path -> Int32 in
        guard let path else { return EINVAL }
        return lstat(path, &info) == 0 ? 0 : errno
      }
      if failure == ENOENT || failure == ENOTDIR { throw ReaderError.damagedAudio }
      guard failure == 0 else { throw ReaderError.storage }
      guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw ReaderError.damagedAudio }
      device = UInt64(truncatingIfNeeded: info.st_dev)
      inode = UInt64(info.st_ino)
      length = Int64(info.st_size)
      #if canImport(Darwin)
      let m = info.st_mtimespec
      let c = info.st_ctimespec
      #else
      let m = info.st_mtim
      let c = info.st_ctim
      #endif
      written = Int64(m.tv_sec)
      writtenNanos = Int64(m.tv_nsec)
      changed = Int64(c.tv_sec)
      changedNanos = Int64(c.tv_nsec)
    }
  }

  private var verifiedFiles: [URL: FileStamp] = [:]
  private(set) var verificationReads = 0

  init(_ files: DeviceFiles) {
    root = files.folder.appendingPathComponent("audio", isDirectory: true)
  }

  private func directory(_ version: ReaderID) -> URL {
    root.appendingPathComponent(version.description, isDirectory: true)
  }

  private func url(_ entry: DownloadFile, version: ReaderID, partial: Bool = false) throws -> URL {
    _ = try entry.path(version)
    guard let suffix = entry.suffix else { throw ReaderError.invalidResponse }
    return directory(version).appendingPathComponent("\(entry.resourceId)-\(entry.sha256).\(partial ? "part" : suffix)")
  }

  private func length(_ url: URL) throws -> Int64 {
    // Darwin URLs can cache the pre-write fileSize. A transfer and its
    // verification reuse this path, so read attributes afresh on each check.
    let attributes = try manager.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular,
      let size = attributes[.size] as? NSNumber, size.int64Value >= 0
    else { throw ReaderError.storage }
    return size.int64Value
  }

  private func verify(_ url: URL, entry: DownloadFile) throws -> Bool {
    do {
      guard try FileStamp(url).length == entry.lengthBytes else { return false }
    } catch ReaderError.damagedAudio {
      return false
    }
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    #if canImport(CryptoKit)
    var hash = SHA256()
    #else
    guard let context = EVP_MD_CTX_new() else { throw ReaderError.storage }
    defer { EVP_MD_CTX_free(context) }
    guard EVP_DigestInit_ex(context, EVP_sha256(), nil) == 1 else { throw ReaderError.storage }
    #endif
    var bytes: Int64 = 0
    while let block = try input.read(upToCount: 256 * 1024), !block.isEmpty {
      try Task.checkCancellation()
      bytes += Int64(block.count)
      #if canImport(CryptoKit)
      hash.update(data: block)
      #else
      let ok = block.withUnsafeBytes { EVP_DigestUpdate(context, $0.baseAddress, block.count) }
      guard ok == 1 else { throw ReaderError.storage }
      #endif
    }
    #if canImport(CryptoKit)
    let digest = hash.finalize()
    #else
    var digest = [UInt8](repeating: 0, count: 32)
    guard EVP_DigestFinal_ex(context, &digest, nil) == 1 else { throw ReaderError.storage }
    #endif
    return bytes == entry.lengthBytes && digest.map { String(format: "%02x", $0) }.joined() == entry.sha256
  }

  func verifiedURL(_ entry: DownloadFile, version: ReaderID, force: Bool = false) throws -> URL {
    try Task.checkCancellation()
    let file = try url(entry, version: version)
    let before = try FileStamp(file)
    guard before.length == entry.lengthBytes else { throw ReaderError.damagedAudio }
    if !force, verifiedFiles[file] == before { return file }
    verifiedFiles[file] = nil
    verificationReads &+= 1
    guard try verify(file, entry: entry), try FileStamp(file) == before else { throw ReaderError.damagedAudio }
    try Task.checkCancellation()
    if verifiedFiles.count >= 128, let evict = verifiedFiles.keys.first { verifiedFiles[evict] = nil }
    verifiedFiles[file] = before
    return file
  }

  func remove(_ version: ReaderID) throws {
    let folder = directory(version)
    verifiedFiles = verifiedFiles.filter { $0.key.deletingLastPathComponent().path != folder.path }
    if manager.fileExists(atPath: folder.path) { try manager.removeItem(at: folder) }
  }

  // Only decide whether to write. Capacity is never stored or sent to a site.
  private func checkSpace(_ manifest: DownloadManifest, indices: [Int]) throws {
    var required: Int64 = 0
    for index in indices {
      let entry = manifest.files[index]
      try Task.checkCancellation()
      let finished = try url(entry, version: manifest.mediaVersionId)
      let partial = try url(entry, version: manifest.mediaVersionId, partial: true)
      if manager.fileExists(atPath: finished.path), try length(finished) == entry.lengthBytes { continue }
      let existing = manager.fileExists(atPath: partial.path) ? try length(partial) : 0
      let missing = existing <= entry.lengthBytes ? entry.lengthBytes - existing : entry.lengthBytes
      guard required <= Int64.max - missing else { throw ReaderError.invalidResponse }
      required += missing
    }
    if required > 0 {
      #if os(iOS)
      let available = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage
      #else
      let available = (try manager.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value
      #endif
      if let available, available < required { throw ReaderError.insufficientSpace }
    }
  }

  struct Sample: Sendable {
    let bytes: Int64
    let networkBytes: Int64
    let track: Int
    var verified = false
    var replacing = false
  }

  func transfer(
    _ manifest: DownloadManifest,
    api: ReaderAPI,
    wifiOnly: Bool = false,
    selection: DownloadSelection? = nil,
    report: @MainActor @Sendable (Sample) -> Void
  ) async throws {
    let version = manifest.mediaVersionId
    try manager.createDirectory(at: directory(version), withIntermediateDirectories: true)
    // Verify a previously completed subset first. Only the explicitly
    // selected files contribute to the space check or network requests.
    let indices: [Int]
    if let selection {
      try selection.validate(manifest, downloaded: .max, complete: false)
      indices = (selection.ready.sorted() + selection.requested.subtracting(selection.ready).sorted()).map { $0 - 1 }
    } else {
      indices = Array(manifest.files.indices)
    }
    try checkSpace(manifest, indices: indices)
    var completed: Int64 = 0
    for index in indices {
      let entry = manifest.files[index]
      try Task.checkCancellation()
      let destination = try url(entry, version: version)
      let partial = try url(entry, version: version, partial: true)
      if try !verify(destination, entry: entry) {
        if selection?.ready.contains(index + 1) == true {
          await report(Sample(bytes: completed, networkBytes: 0, track: index + 1, replacing: true))
          try Task.checkCancellation()
        }
        if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
        try await download(
          entry,
          from: api,
          manifest: manifest,
          partial: partial,
          completed: completed,
          track: index + 1,
          wifiOnly: wifiOnly,
          report: report
        )
        try Task.checkCancellation()
        guard try verify(partial, entry: entry) else {
          try? manager.removeItem(at: partial)
          throw ReaderError.damagedAudio
        }
        try manager.moveItem(at: partial, to: destination)
      }
      completed += entry.lengthBytes
      await report(Sample(bytes: completed, networkBytes: 0, track: index + 1, verified: true))
    }
  }

  private func download(
    _ entry: DownloadFile,
    from api: ReaderAPI,
    manifest: DownloadManifest,
    partial: URL,
    completed: Int64,
    track: Int,
    wifiOnly: Bool,
    report: @MainActor @Sendable (Sample) -> Void
  ) async throws {
    if manager.fileExists(atPath: partial.path), try length(partial) > entry.lengthBytes {
      try manager.removeItem(at: partial)
    }
    if !manager.fileExists(atPath: partial.path) {
      var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
      #if os(iOS)
      attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
      #endif
      guard manager.createFile(atPath: partial.path, contents: nil, attributes: attributes) else {
        throw ReaderError.storage
      }
    }
    var offset = try length(partial)
    let output = try FileHandle(forWritingTo: partial)
    defer { try? output.close() }
    try output.seek(toOffset: UInt64(offset))
    await report(Sample(bytes: completed + offset, networkBytes: 0, track: track))
    while offset < entry.lengthBytes {
      try Task.checkCancellation()
      guard manifest.offlineValidUntil > Date() else { throw ReaderError.offlineExpired }
      let block = try await api.chunk(entry, version: manifest.mediaVersionId, offset: offset, wifiOnly: wifiOnly)
      try Task.checkCancellation()
      do { try output.write(contentsOf: block) } catch CocoaError.fileWriteOutOfSpace {
        throw ReaderError.insufficientSpace
      } catch { throw ReaderError.storage }
      offset += Int64(block.count)
      await report(Sample(bytes: completed + offset, networkBytes: Int64(block.count), track: track))
    }
    try output.synchronize()
  }
}

/// Measure only bytes returned by the network. Verifying existing tracks
/// and seeking to a partial file must not inflate transfer speed.
struct TransferMeter {
  private var stamp: ContinuousClock.Instant
  private var received: Int64 = 0
  private(set) var bytesPerSecond: Int64?
  private(set) var last: AudioFiles.Sample?

  init(now: ContinuousClock.Instant = .now) { stamp = now }

  mutating func sample(_ value: AudioFiles.Sample, now: ContinuousClock.Instant = .now) -> Bool {
    let first = last == nil
    last = value
    received += value.networkBytes
    let elapsed = stamp.duration(to: now)
    guard elapsed >= .milliseconds(500) else { return first }
    let parts = elapsed.components
    let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    let speed = Double(received) / seconds
    if received > 0 {
      let smooth = bytesPerSecond.map { Double($0) * 0.65 + speed * 0.35 } ?? speed
      bytesPerSecond = Int64(smooth.rounded())
    } else {
      bytesPerSecond = nil
    }
    received = 0
    stamp = now
    return true
  }
}
