import Foundation
import Observation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AppVersion: Hashable, Comparable, Sendable, CustomStringConvertible {
  private let numbers: [Int]

  init?(_ string: String) {
    let components = string.split(separator: ".", omittingEmptySubsequences: false)
    guard components.count == 3 else { return nil }
    var parsed: [Int] = []
    for part in components {
      guard (1...9).contains(part.count), part.utf8.allSatisfy({ (48...57).contains($0) }),
        let number = Int(part), String(number) == part
      else { return nil }
      parsed.append(number)
    }
    numbers = parsed
  }

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
  var description: String { numbers.map(String.init).joined(separator: ".") }
  static var installed: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.2"
  }
}

struct PublishedUpdate: Sendable, Identifiable {
  static let repo = "hicocos/AudioBooth-audnext"
  let version: AppVersion
  let notes: String
  let size: Int64
  let checksum: String?
  let page: URL
  let ipa: URL
  var id: String { version.description }

  init(_ data: Data) throws {
    struct Release: Decodable {
      struct Asset: Decodable {
        let name: String
        let size: Int64
        let state: String
        let digest: String?
        let browserDownloadUrl: String
      }
      let tagName: String
      let htmlUrl: String
      let body: String?
      let draft: Bool
      let prerelease: Bool
      let assets: [Asset]
    }
    let release = try Wire.decode(Release.self, from: data)
    let tag = release.tagName
    let base = "https://github.com/\(Self.repo)/releases"
    guard !release.draft, !release.prerelease, tag.first == "v",
      let version = AppVersion(String(tag.dropFirst())), release.htmlUrl == "\(base)/tag/\(tag)",
      let page = URL(string: release.htmlUrl)
    else { throw ReaderError.invalidResponse }
    let expected = "Audnext-\(version)-unsigned.ipa"
    let matches = release.assets.filter { $0.name == expected && $0.state == "uploaded" }
    guard matches.count == 1, let asset = matches.first, asset.size > 0,
      asset.browserDownloadUrl == "\(base)/download/\(tag)/\(expected)",
      let ipa = URL(string: asset.browserDownloadUrl)
    else {
      throw ReaderError.explanation("新版本尚未提供完整的 iPhone 安装包。")
    }
    if let digest = asset.digest {
      guard digest.hasPrefix("sha256:"), digest.utf8.count == 71,
        digest.utf8.dropFirst(7).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
      else {
        throw ReaderError.invalidResponse
      }
      checksum = String(digest.dropFirst(7))
    } else {
      checksum = nil
    }
    self.version = version
    self.page = page
    self.ipa = ipa
    size = asset.size
    notes = String((release.body ?? "").prefix(12_000)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // Keep one cookie-free session for the public release endpoint. It shares
  // neither site credentials nor the lifetime of a signed-in reader.
  private static let releases = SiteTransport()

  static func latest(via transport: any Transport = releases) async throws -> Self {
    guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
      throw ReaderError.invalidResponse
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    request.httpShouldHandleCookies = false
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Audnext-iOS", forHTTPHeaderField: "User-Agent")
    let response = try await transport.send(request)
    guard response.status == 200, response.data.count <= 2 * 1024 * 1024 else {
      throw ReaderError.explanation("暂时无法读取 GitHub 发布信息，请稍后重试。")
    }
    return try Self(response.data)
  }
}

@MainActor @Observable
final class AppUpdates {
  private let defaults: UserDefaults
  private let current: String
  var automatic: Bool { didSet { defaults.set(automatic, forKey: "updates.automatic") } }
  private(set) var checking = false
  private(set) var status: String?
  var offered: PublishedUpdate?

  init(defaults: UserDefaults = .standard, current: String = AppVersion.installed) {
    self.defaults = defaults
    self.current = current
    automatic = defaults.bool(forKey: "updates.automatic")
  }

  func later(_ update: PublishedUpdate, now: Date = Date()) {
    defaults.set(update.id, forKey: "updates.deferredVersion")
    defaults.set(now, forKey: "updates.deferredAt")
    offered = nil
  }

  func check(
    manual: Bool = false,
    now: Date = Date(),
    fetch: @Sendable () async throws -> PublishedUpdate = { try await PublishedUpdate.latest() }
  ) async {
    guard !checking && (manual || automatic), let current = AppVersion(current) else { return }
    if !manual, let last = defaults.object(forKey: "updates.checkedAt") as? Date,
      (0..<(6 * 3600.0)).contains(now.timeIntervalSince(last))
    {
      return
    }
    defaults.set(now, forKey: "updates.checkedAt")
    checking = true
    defer { checking = false }
    status = nil
    do {
      let result = try await fetch()
      guard !Task.isCancelled, manual || automatic else { return }
      guard result.version > current else {
        status = "当前已是最新版本。"
        return
      }
      status = "发现新版本 \(result.id)"
      if !manual, result.id == defaults.string(forKey: "updates.deferredVersion"),
        let last = defaults.object(forKey: "updates.deferredAt") as? Date,
        (0..<86_400.0).contains(now.timeIntervalSince(last))
      {
        return
      }
      offered = result
    } catch {
      if manual && !Task.isCancelled { status = "无法检查更新，请确认能连接 GitHub 后重试。" }
    }
  }
}
