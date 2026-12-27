import Foundation
import Testing

@testable import AudnextCore

private func releaseJSON(_ version: String, owner: String = PublishedUpdate.repo, draft: Bool = false) -> Data {
  let root = "https://github.com/\(owner)/releases"
  let package = "Audnext-\(version)-unsigned.ipa"
  return Data(
    """
    {"tag_name":"v\(version)","html_url":"\(root)/tag/v\(version)","body":"更新",
    "draft":\(draft),"prerelease":false,"assets":[{"name":"\(package)","state":"uploaded","size":6400000,
    "digest":"sha256:\(String(repeating:"1",count:64))","browser_download_url":"\(root)/download/v\(version)/\(package)"}]}
    """.utf8
  )
}

@Test func officialUpdateMustMatchTagArtifactAndRepository() async throws {
  let stub = Stub { request, _ in
    #expect(request.url?.absoluteString == "https://api.github.com/repos/hicocos/AudioBooth-audnext/releases/latest")
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil && !request.httpShouldHandleCookies)
    #expect(
      request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Origin") == nil
    )
    return Response(200, data: releaseJSON("0.0.10"))
  }
  let update = try await PublishedUpdate.latest(via: stub)
  let current = try #require(AppVersion("0.0.9"))
  #expect(update.version > current)
  #expect(update.checksum?.count == 64)
  #expect(throws: ReaderError.invalidResponse) {
    try PublishedUpdate(releaseJSON("0.0.10", owner: "someone/unrelated"))
  }
  #expect(throws: ReaderError.invalidResponse) { try PublishedUpdate(releaseJSON("0.0.10", draft: true)) }
  for version in ["0.0.2-rc.1", "1.02.3", "0.0.2/abc", "0.0", "2.0.0+7"] {
    #expect(AppVersion(version) == nil)
  }
}

@Test @MainActor func sixHourChecksAndVersionSpecificReminder() async throws {
  let key = ReaderID().description
  let store = try #require(UserDefaults(suiteName: key))
  defer { store.removePersistentDomain(forName: key) }
  let updates = AppUpdates(defaults: store, current: "0.0.2")
  let next = try PublishedUpdate(releaseJSON("0.0.3"))
  let later = try PublishedUpdate(releaseJSON("0.0.4"))
  let now = Date()
  await updates.check(now: now) { next }
  #expect(updates.offered == nil)
  updates.automatic = true
  await updates.check(now: now) { next }
  #expect(updates.offered?.id == next.id)
  updates.later(next, now: now)
  let reboot = AppUpdates(defaults: store, current: "0.0.2")
  await reboot.check(now: now.addingTimeInterval(21599)) { later }
  #expect(reboot.offered == nil)
  await reboot.check(now: now.addingTimeInterval(21600)) { next }
  #expect(reboot.offered == nil)
  await reboot.check(now: now.addingTimeInterval(43200)) { later }
  #expect(reboot.offered?.id == later.id)
  reboot.later(later, now: now.addingTimeInterval(43201))
  await reboot.check(now: now.addingTimeInterval(43201 + 86400)) { later }
  #expect(reboot.offered?.id == later.id)
  reboot.later(later)
  await reboot.check(manual: true, now: now) { later }
  #expect(reboot.offered?.id == later.id)
}

@Test func bundledChangelogMatchesInstalledVersionAndOfficialLinks() throws {
  let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("CHANGELOG.md")
  let entries = ReleaseChanges.catalog(try String(contentsOf: path, encoding: .utf8))
  let current = try #require(entries.first)
  #expect(current.id == AppVersion.installed)
  #expect(current.groups.count >= 4 && current.groups.allSatisfy { !$0.entries.isEmpty })
  #expect(entries.map(\.version) == entries.map(\.version).sorted(by: >))
  for entry in entries {
    #expect(
      entry.page?.absoluteString == "https://github.com/hicocos/AudioBooth-audnext/releases/tag/v\(entry.version)"
    )
  }
  #expect(entries.contains { $0.id == "0.0.2" })
}

@Test func updateHighlightsStripFormattingAndLeaveDownloadsToVerifiedLinks() {
  let details = """
    **iPhone**
    [安装包](https://example.org/check)
    ## 本次更新
    - **播放器**　继续播放
    - [书架](https://example.org/info)　批量选集

    **SHA-256**
    00000000000000000000
    """
  let result = ReleaseChanges.highlights(details)
  #expect(result == "• 播放器　继续播放\n\n• 书架　批量选集")
  #expect(ReleaseChanges.highlights("只有一条更新") == "只有一条更新")
  #expect(ReleaseChanges.highlights("## New Features\r\n- New player") == "• New player")
  let catalog = ReleaseChanges.catalog("## 0.0.3（构建号 3）\n- 变更\n## ../invalid\n- 未知版本\n## 0.0.3\n- 重复版本")
  #expect(catalog.count == 1 && catalog.first?.groups.first?.entries == ["变更"])
}
