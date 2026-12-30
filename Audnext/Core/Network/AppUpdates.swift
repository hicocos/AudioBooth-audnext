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
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.6"
  }
  static var installedBuild: Int? {
    guard let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
    return buildNumber(text)
  }

  static func buildNumber(_ text: String) -> Int? {
    guard (1...9).contains(text.utf8.count), let number = Int(text), number > 0, String(number) == text else {
      return nil
    }
    return number
  }

}

enum UpdateSource: String, Sendable {
  case github = "GitHub"
  case documentation = "文档站"
}

struct PublishedUpdate: Sendable, Identifiable {
  static let repo = "hicocos/AudioBooth-audnext"
  static let mirrorFeed = "https://docs.audnext.com/downloads/ios/latest.json"
  static let maximumPackageSize: Int64 = 32 * 1024 * 1024
  let source: UpdateSource
  let version: AppVersion
  let build: Int?
  let notes: String
  let size: Int64
  let checksum: String?
  let page: URL
  let ipa: URL
  var id: String { build.map { "\(version)+\($0)" } ?? version.description }
  var displayVersion: String { build.map { "\(version)（构建号 \($0)）" } ?? version.description }

  func isNewer(than current: AppVersion, installedBuild: Int?) -> Bool {
    if version != current { return version > current }
    guard let build, let installedBuild, installedBuild > 0 else { return false }
    return build > installedBuild
  }

  /// Only use the single dedicated build field in the release header.
  /// A number in the change log could refer to another platform or version.
  private static func headerBuild(_ body: String?) -> Int? {
    guard let first = body?.prefix(2048).split(maxSplits: 1, whereSeparator: \.isNewline).first else { return nil }
    let fields = first.split(separator: "·").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { $0.hasPrefix("构建号") }
    let prefix = "构建号 **"
    guard fields.count == 1, let field = fields.first, field.hasPrefix(prefix), field.hasSuffix("**") else {
      return nil
    }
    return AppVersion.buildNumber(String(field.dropFirst(prefix.count).dropLast(2)))
  }

  var filename: String { "Audnext-\(version)-unsigned.ipa" }
  var mirror: URL? { URL(string: "https://docs.audnext.com/downloads/ios/\(version)/\(filename)") }
  var canVerify: Bool { checksum != nil && size <= Self.maximumPackageSize }

  private static func validDigest(_ digest: String) -> Bool {
    digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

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
      guard digest.hasPrefix("sha256:"), Self.validDigest(String(digest.dropFirst(7))) else {
        throw ReaderError.invalidResponse
      }
      checksum = String(digest.dropFirst(7))
    } else {
      checksum = nil
    }
    source = .github
    build = Self.headerBuild(release.body)
    self.version = version
    self.page = page
    self.ipa = ipa
    size = asset.size
    notes = ReleaseChanges.highlights(String((release.body ?? "").prefix(12_000)))
  }

  /// The optional feed is published alongside the static documentation.
  /// Never follow a URL supplied by its body. Both hosts and paths are
  /// derived locally from a canonical three-part release version.
  init(documentation data: Data) throws {
    struct Feed: Decodable {
      let format: Int
      let platform: String
      let repository: String
      let version: String
      let build: Int?
      let filename: String
      let bytes: Int64
      let sha256: String
      let changes: [String]
    }
    guard data.count <= 64 * 1024 else { throw ReaderError.invalidResponse }
    let feed = try Wire.decode(Feed.self, from: data)
    guard feed.format == 1, feed.platform == "iphoneos", feed.repository == Self.repo,
      let version = AppVersion(feed.version), feed.filename == "Audnext-\(version)-unsigned.ipa",
      feed.build.map({ (1...999_999_999).contains($0) }) != false,
      feed.bytes > 0, Self.validDigest(feed.sha256), (1...24).contains(feed.changes.count),
      feed.changes.allSatisfy({ !$0.isEmpty && $0.count <= 600 && !$0.contains(where: \.isNewline) }),
      let page = URL(string: "https://github.com/\(Self.repo)/releases/tag/v\(version)"),
      let ipa = URL(string: "https://github.com/\(Self.repo)/releases/download/v\(version)/\(feed.filename)")
    else { throw ReaderError.invalidResponse }
    source = .documentation
    build = feed.build
    self.version = version
    self.page = page
    self.ipa = ipa
    checksum = feed.sha256
    size = feed.bytes
    notes = feed.changes.map { "• " + $0 }.joined(separator: "\n\n")
  }

  // Only manual checks or saving a package may contact the documentation
  // site. Never attach the user's account, server origin or cookies.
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
  static func documented(via transport: any Transport = releases) async throws -> Self {
    guard let url = URL(string: mirrorFeed) else { throw ReaderError.invalidResponse }
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
    request.setValue("Audnext-iOS", forHTTPHeaderField: "User-Agent")
    let response = try await transport.send(request)
    try Task.checkCancellation()
    guard response.status == 200, response.mimeType == "application/json" else { throw ReaderError.invalidResponse }
    return try Self(documentation: response.data)
  }

  /// Download only after an explicit tap. Export is offered only for the
  /// exact byte count and SHA-256 announced by the chosen release source.
  func verifiedPackage(via transport: any Transport = releases) async throws -> Data {
    try Task.checkCancellation()
    guard canVerify, let checksum, let mirror else { throw ReaderError.invalidResponse }
    var request = URLRequest(url: mirror)
    request.timeoutInterval = 35
    request.httpShouldHandleCookies = false
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("Audnext-iOS", forHTTPHeaderField: "User-Agent")
    let response = try await transport.send(request)
    try Task.checkCancellation()
    guard response.status == 200 else {
      throw ReaderError.explanation("文档站暂时无法提供此版本，请稍后重试或从 GitHub 下载。")
    }
    let bytes = response.data
    guard bytes.count == size, bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]), Wire.digest(bytes) == checksum else {
      throw ReaderError.explanation("文件大小或 SHA-256 校验未通过，未保存安装包。请重新下载。")
    }
    try Task.checkCancellation()
    return bytes
  }

}

@MainActor @Observable
final class AppUpdates {
  private let defaults: UserDefaults
  private let current: String
  private let installedBuild: Int?
  var automatic: Bool { didSet { defaults.set(automatic, forKey: "updates.automatic") } }
  private(set) var checking = false
  private(set) var status: String?
  var offered: PublishedUpdate?

  init(
    defaults: UserDefaults = .standard,
    current: String = AppVersion.installed,
    installedBuild: Int? = AppVersion.installedBuild
  ) {
    self.installedBuild = installedBuild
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
    source: UpdateSource = .github,
    fetch: (@Sendable () async throws -> PublishedUpdate)? = nil
  ) async {
    guard !checking && (manual || (automatic && source == .github)), let current = AppVersion(current) else {
      return
    }
    if !manual, let last = defaults.object(forKey: "updates.checkedAt") as? Date,
      (0..<(6 * 3600.0)).contains(now.timeIntervalSince(last))
    {
      return
    }
    if source == .github { defaults.set(now, forKey: "updates.checkedAt") }
    checking = true
    defer { checking = false }
    status = nil
    do {
      let result: PublishedUpdate
      if let fetch {
        result = try await fetch()
      } else if source == .github {
        result = try await PublishedUpdate.latest()
      } else {
        result = try await PublishedUpdate.documented()
      }
      guard !Task.isCancelled, manual || automatic else { return }
      guard result.isNewer(than: current, installedBuild: installedBuild) else {
        status = source == .github ? "当前已是最新版本。" : "文档站暂无更高版本。"
        return
      }
      status = "发现新版本 \(result.displayVersion)"
      if !manual, result.id == defaults.string(forKey: "updates.deferredVersion"),
        let last = defaults.object(forKey: "updates.deferredAt") as? Date,
        (0..<86_400.0).contains(now.timeIntervalSince(last))
      {
        return
      }
      offered = result
    } catch {
      if manual && !Task.isCancelled {
        status = source == .github ? "无法连接 GitHub，可改用文档站检查。" : "无法读取文档站版本，请稍后重试。"
      }
    }
  }
}

/// The bundled changelog is the same file linked from the repository.
/// Only version headings generate links, always under the iOS repository.
struct ReleaseChanges: Identifiable, Sendable {
  struct Group: Sendable {
    let title: String?
    var entries: [String]
  }
  let version: AppVersion
  var groups: [Group]
  var id: String { version.description }
  var page: URL? { URL(string: "https://github.com/\(PublishedUpdate.repo)/releases/tag/v\(id)") }

  static func catalog(_ contents: String) -> [ReleaseChanges] {
    var result: [ReleaseChanges] = []
    var seen = Set<AppVersion>()
    var current: ReleaseChanges?
    var title: String?
    for source in contents.split(whereSeparator: \.isNewline) {
      let line = source.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("## ") {
        if let current, !current.groups.isEmpty { result.append(current) }
        current = nil
        title = nil
        let number = line.dropFirst(3).prefix { $0.isNumber || $0 == "." }
        if let version = AppVersion(String(number)), seen.insert(version).inserted {
          current = ReleaseChanges(version: version, groups: [])
        }
      } else if line.hasPrefix("### ") {
        title = String(line.dropFirst(4))
      } else if current != nil && !line.isEmpty && !line.hasPrefix("#") {
        let text = plain(line)
        guard !text.isEmpty else { continue }
        if current?.groups.isEmpty == true || current?.groups.last?.title != title {
          current?.groups.append(Group(title: title, entries: []))
        }
        if let index = current?.groups.indices.last { current?.groups[index].entries.append(text) }
      }
    }
    if let current, !current.groups.isEmpty { result.append(current) }
    return result
  }

  /// Prefer the actual change list over repeated installation links,
  /// screenshots and checksum text in GitHub's Markdown response.
  static func highlights(_ body: String) -> String {
    let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    let start = lines.firstIndex(where: { $0 == "## 本次更新" || $0 == "## 更新内容" }).map { $0 + 1 } ?? 0
    let changes = lines.dropFirst(start).prefix { start == 0 || !$0.hasPrefix("## ") }
    let bullets = changes.filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
      .map(plain).filter { !$0.isEmpty }
    if !bullets.isEmpty { return bullets.map { "• " + $0 }.joined(separator: "\n\n") }
    return changes.map(plain).filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  private static func plain(_ line: String) -> String {
    let text = line.hasPrefix("- ") || line.hasPrefix("* ") ? String(line.dropFirst(2)) : line
    return text.replacingOccurrences(of: #"!?\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
      .replacingOccurrences(of: "**", with: "")
      .replacingOccurrences(of: "\u{60}", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
