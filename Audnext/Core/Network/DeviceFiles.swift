import Foundation

/// Each login can only see work belonging to the same site, reader AND device.
/// Keep unacknowledged writes in Application Support, outside purgeable caches.
struct DeviceFiles: Sendable {
  let folder: URL

  init(identity: ReaderIdentity, root: URL? = nil) throws {
    do {
      let base =
        try root
        ?? FileManager.default.url(
          for: .applicationSupportDirectory,
          in: .userDomainMask,
          appropriateFor: nil,
          create: true
        )
      var directory = base.appendingPathComponent("Audnext", isDirectory: true)
        .appendingPathComponent(identity.deviceKey, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      #if os(iOS)
      var resource = URLResourceValues()
      resource.isExcludedFromBackup = true
      try directory.setResourceValues(resource)
      #endif
      folder = directory
    } catch { throw ReaderError.storage }
  }

  func load<T: Decodable>(_ name: String) throws -> T? {
    do {
      let data = try Data(contentsOf: folder.appendingPathComponent(name))
      return try Wire.decode(from: data)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch { throw ReaderError.storage }
  }

  /// Decode larger optional companions away from the UI thread. Callers
  /// revalidate the active account or edition before using a returned value.
  func readCompanion<T: Decodable & Sendable>(_ type: T.Type, named name: String) async -> T? {
    guard !Task.isCancelled else { return nil }
    return try? load(name)
  }

  func save<T: Encodable>(_ value: T, as name: String) throws {
    do {
      try saveEncoded(Wire.encode(value), as: name)
    } catch { throw ReaderError.storage }
  }

  func saveEncoded(_ data: Data, as name: String) throws {
    do {
      var options: Data.WritingOptions = [.atomic]
      #if os(iOS)
      options.insert(.completeFileProtectionUntilFirstUserAuthentication)
      #endif
      try data.write(to: folder.appendingPathComponent(name), options: options)
    } catch { throw ReaderError.storage }
  }
}

extension DeviceFiles {
  func names(ending suffix: String) throws -> [String] {
    do { return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(suffix) } } catch
    { throw ReaderError.storage }
  }

  func remove(_ name: String) throws {
    do { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) } catch CocoaError.fileNoSuchFile {
    } catch { throw ReaderError.storage }
  }
}
