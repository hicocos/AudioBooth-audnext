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

private func documentedRelease(package: Data, version: String = "0.0.9") -> Data {
  Data(
    """
    {"format":1,"platform":"iphoneos","repository":"\(PublishedUpdate.repo)","version":"\(version)",
    "filename":"Audnext-\(version)-unsigned.ipa","bytes":\(package.count),"sha256":"\(Wire.digest(package))",
    "changes":["离线收听","手动检查更新"]}
    """.utf8
  )
}

@Test func manualDocumentationFeedAndSaveOnlyUseFixedPublicURLs() async throws {
  let package = Data([80, 75, 3, 4, 5, 6, 7, 8])
  let transport = Stub { request, _ in
    #expect(request.httpMethod == "GET" && !request.httpShouldHandleCookies)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.value(forHTTPHeaderField: "Origin") == nil)
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    if request.url?.absoluteString == "https://docs.audnext.com/downloads/ios/latest.json" {
      return Response(200, data: documentedRelease(package: package), mimeType: "application/json")
    }
    #expect(request.url?.absoluteString == "https://docs.audnext.com/downloads/ios/0.0.9/Audnext-0.0.9-unsigned.ipa")
    return Response(200, data: package)
  }
  let release = try await PublishedUpdate.documented(via: transport)
  #expect(release.source == .documentation && release.canVerify && release.id == "0.0.9")
  #expect(release.notes.contains("离线收听") && release.size == 8)
  #expect(
    release.ipa.absoluteString
      == "https://github.com/\(PublishedUpdate.repo)/releases/download/v0.0.9/\(release.filename)"
  )
  #expect(try await release.verifiedPackage(via: transport) == package)
  #expect(await transport.all().count == 2)
}

@Test func invalidManifestOrDamagedPackageIsNeverOfferedForExport() async throws {
  let package = Data([80, 75, 3, 4, 0, 0, 1])
  let valid = documentedRelease(package: package)
  let text = String(decoding: valid, as: UTF8.self)
  for (original, wrong) in [
    ("iphoneos", "android"), ("0.0.9", "0.0.9-beta"), ("Audnext-0.0.9", "Audnext-0.0.8"),
    ("Audnext-0.0.9", "../Audnext-0.0.9"), ("hicocos", "fork"), ("format\":1", "format\":2"),
    (Wire.digest(package), "bogus"), ("bytes\":7", "bytes\":0"),
  ] {
    #expect(throws: ReaderError.self) {
      try PublishedUpdate(documentation: Data(text.replacingOccurrences(of: original, with: wrong).utf8))
    }
  }
  let release = try PublishedUpdate(documentation: valid)
  for reply in [
    Response(206, data: package), Response(200, data: Data(package.dropLast())),
    Response(200, data: Data([80, 75, 3, 4, 0, 0, 2])), Response(200, data: Data("<html/>".utf8)),
    Response(404),
  ] {
    await #expect(throws: ReaderError.self) { try await release.verifiedPackage(via: Stub { _, _ in reply }) }
  }
  let html = Data("<html/>".utf8)
  let invalid = try PublishedUpdate(documentation: documentedRelease(package: html))
  await #expect(throws: ReaderError.self) {
    try await invalid.verifiedPackage(via: Stub { _, _ in Response(200, data: html) })
  }
  let oversized = try PublishedUpdate(
    documentation: Data(text.replacingOccurrences(of: "bytes\":7", with: "bytes\":99000000").utf8)
  )
  #expect(!oversized.canVerify)
  let unused = Stub { _, _ in Response(200, data: package) }
  await #expect(throws: ReaderError.self) { try await oversized.verifiedPackage(via: unused) }
  #expect(await unused.all().isEmpty)
}

@Test @MainActor func mirrorRequiresManualIntentAndDoesNotSuppressTheNextGitHubCheck() async throws {
  let suite = ReaderID().description
  let store = try #require(UserDefaults(suiteName: suite))
  defer { store.removePersistentDomain(forName: suite) }
  let updates = AppUpdates(defaults: store, current: "0.0.4")
  updates.automatic = true
  let feed = try PublishedUpdate(documentation: documentedRelease(package: Data([80, 75, 3, 4])))
  await updates.check(source: .documentation) {
    Issue.record("Mirror was used in the background"); return feed
  }
  #expect(updates.offered == nil)
  await updates.check(manual: true, source: .documentation) { feed }
  #expect(updates.offered?.source == .documentation)
  updates.offered = nil
  let next = try PublishedUpdate(releaseJSON("0.0.10"))
  await updates.check { next }
  #expect(updates.offered?.source == .github && updates.offered?.id == "0.0.10")
}

@Test func cancellingAFileSaveDiscardsEvenALateCorrectDownload() async throws {
  let package = Data([80, 75, 3, 4])
  let update = try PublishedUpdate(documentation: documentedRelease(package: package))
  let gate = AsyncStream<Void>.makeStream()
  defer { gate.continuation.finish() }
  let stub = Stub { _, _ in
    for await _ in gate.stream { break }
    return Response(200, data: package)
  }
  let task = Task { try await update.verifiedPackage(via: stub) }
  for _ in 0..<200 {
    if !(await stub.all().isEmpty) { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  try #require(await stub.all().count == 1)
  task.cancel()
  gate.continuation.finish()
  await #expect(throws: CancellationError.self) { try await task.value }
}

private func rebuilt(_ number: Int, version: String = "0.0.6", extra: String = "") throws -> PublishedUpdate {
  let data = releaseJSON(version)
  var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  fields["body"] = "Audnext \(version) IPA　·　构建号 **\(number)**　·　iPhone\(extra)\n\n## 本次更新\n\n- 修复上一构建号 **500** 的问题。"
  return try PublishedUpdate(JSONSerialization.data(withJSONObject: fields))
}

@Test @MainActor func sameVersionReissueRequiresAHigherBuildAndHasIndependentReminder() async throws {
  let suite = ReaderID().description
  let store = try #require(UserDefaults(suiteName: suite))
  defer { store.removePersistentDomain(forName: suite) }
  let installed = try #require(AppVersion("0.0.6"))
  let updates = AppUpdates(defaults: store, current: "0.0.6", installedBuild: 6)
  updates.automatic = true
  let new = try rebuilt(7)
  let next = try rebuilt(8)
  #expect(new.build == 7 && new.filename == "Audnext-0.0.6-unsigned.ipa")
  #expect(new.id != next.id && new.ipa == next.ipa && new.page == next.page)
  #expect(!new.isNewer(than: installed, installedBuild: nil))
  #expect(try !rebuilt(6).isNewer(than: installed, installedBuild: 6))
  #expect(try !rebuilt(5).isNewer(than: installed, installedBuild: 6))
  #expect(try !rebuilt(50, version: "0.0.5").isNewer(than: installed, installedBuild: 6))
  #expect(try rebuilt(1, version: "0.0.7").isNewer(than: installed, installedBuild: 6))
  #expect(try rebuilt(0).build == nil)
  #expect(try rebuilt(7, extra: " · 构建号 **8**").build == nil)
  #expect(try PublishedUpdate(releaseJSON("0.0.6")).build == nil)
  let now = Date()
  await updates.check(now: now) { new }
  #expect(updates.offered?.id == new.id)
  updates.later(new, now: now)
  await updates.check(now: now.addingTimeInterval(22_000)) { new }
  #expect(updates.offered == nil)
  await updates.check(now: now.addingTimeInterval(44_000)) { next }
  #expect(updates.offered?.build == 8)
}

@Test func mirrorAndReleaseAgreeOnTheBuildWithoutChangingTheIPAPath() throws {
  let data = documentedRelease(package: Data([80, 75, 3, 4]), version: "0.0.6")
  var feed = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  let legacy = try PublishedUpdate(documentation: data)
  let official = try rebuilt(6)
  #expect(legacy.build == nil)
  feed["build"] = 6
  let mirror = try PublishedUpdate(documentation: JSONSerialization.data(withJSONObject: feed))
  #expect(mirror.id == official.id && mirror.ipa == official.ipa && mirror.filename == legacy.filename)
  for invalid in [-1, 0, 1_000_000_000] {
    feed["build"] = invalid
    let damaged = try JSONSerialization.data(withJSONObject: feed)
    #expect(throws: ReaderError.invalidResponse) { try PublishedUpdate(documentation: damaged) }
  }
}
