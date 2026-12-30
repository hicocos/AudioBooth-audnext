#if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Isolated sample library used for local and CI layout checks. This file has
/// no code in device builds. The sample transport never contacts a server.
@MainActor
struct SimulatorPreview: View {
  let mode: String
  @Environment(AppModel.self) private var model
  @State private var reader: ReaderContext?
  @State private var error: String?

  var body: some View {
    Group {
      if mode == "login" {
        SignInScreen()
      } else if let reader {
        sample(reader).environment(reader).modifier(
          ReaderAppearance(reader: reader)
        )
      } else {
        Text(error ?? "正在读取示例书库…")
      }
    }
    .task {
      guard reader == nil, mode != "login" else { return }
      do {
        let fixture = try PreviewTransport(
          longTitle: ["long-home", "large-home", "large-book", "mini"].contains(mode),
          longIntroduction: mode == "intro",
          history: mode == "history" || mode == "finished-history",
          extendedTracks: ["choose-download", "large-choose-download", "review-tracks"].contains(mode)
        )
        let site = Site(origin: try Origin("https://reader.example.invalid"), store: PreviewStore(), transport: fixture)
        let api = ReaderAPI(site: site, tokens: try Credentials(fixture.login, origin: site.origin), remember: false)
        let rules = try await site.rules()
        if [
          "downloads", "large-downloads", "local-directory", "local-album", "search", "review", "inspect", "storage",
          "offline-shelf",
        ].contains(mode) {
          try fixture.saveDownloads(in: DeviceFiles(identity: api.identity))
        }
        let view = try ReaderContext(api: api, site: site, rules: rules, network: model.network)
        view.settings.blueAccent = mode == "search" || mode == "night"
        view.settings.theme = ["night", "long-home", "black"].contains(mode) ? "dark" : "light"
        if mode == "classic" { view.settings.glass = false; view.settings.accent = .iris }
        if mode == "dots" { view.settings.glassPattern = .dots; view.settings.accent = .maple }
        if mode == "waves" { view.settings.glassPattern = .tide; view.settings.accent = .ocean }
        if mode == "black" { view.settings.trueBlack = true }
        if mode == "solid" { view.settings.followCover = false; view.settings.accent = .iris }
        view.library.account = try await api.account()
        view.unread = 2
        await view.library.reloadLibraries()
        await view.library.reloadHome()
        if mode == "sleep" || mode == "night" { view.settings.nightPlayer = true }
        if mode == "sleep" { view.settings.theme = "dark" }
        if [
          "player", "night", "black", "solid", "effects", "repeat", "speed", "sleep", "captions", "chapters", "wide",
          "large", "queue",
          "skip", "choose-download", "large-choose-download", "review-tracks", "undo", "favorite-queue",
          "favorite-player", "mini",
        ].contains(
          mode
        ) {
          view.tab = mode == "mini" ? .home : .player
          let detail = try await api.book(fixture.book)
          view.player.book = detail
          view.player.timeline = detail.timeline
          view.player.current = PlayRequest(detail.id, title: detail.title)
          view.player.positionMs = 1_172_000
          view.player.state = .paused
          if mode == "queue", let timeline = detail.timeline {
            let entries = timeline.tracks.map {
              PlayRequest(
                detail.id,
                title: detail.title,
                selection: TrackSelection(version: timeline.mediaVersionId, track: $0)
              )
            }
            view.player.current = entries[0]
            view.player.queue =
              Array(entries.dropFirst()) + fixture.samples.dropFirst().map { PlayRequest($0.id, title: $0.title) }
          }
          if ["favorite-queue", "favorite-player"].contains(mode),
            let timeline = detail.timeline, let album = fixture.samples.first
          {
            let entries = timeline.tracks.map {
              FavoriteTrack(item: album, track: $0, playable: true, mediaVersionId: timeline.mediaVersionId)
            }
            let start = try await api.favoriteStart(album: album.id, visible: Page(items: entries, nextCursor: "later"))
            view.player.current = start.current
            view.player.replaceFollowing(
              start.following,
              after: start.current,
              precededBy: start.earlier,
              favorites: start.source
            )
          }
          if mode == "skip" { view.player.positionMs = 78_300 }
          if mode == "undo" {
            view.settings.showSeekUndo = true
            view.settings.backOverride = 5_000
            view.player.seekStep = 30_000
            view.player.userSeek(1_202_000)
          } else {
            view.settings.showSeekUndo = false
            view.settings.backOverride = 0
          }
          if ["night", "speed", "wide"].contains(mode) {
            view.player.useAlbumSpeed(true)
            view.player.setSpeed(1.25)
          }
          if ["night", "sleep"].contains(mode) {
            view.settings.fadeSeconds = 30
            view.player.setSleep(minutes: 25)
          }
        }
        if mode == "preparing" {
          let book = try await api.book(fixture.book)
          let entry = PlayRequest(book.id, title: book.title)
          view.tab = .player
          // The directory arrived, but the site has not yet confirmed a cursor.
          view.player.current = entry
          view.player.book = book
          view.player.timeline = book.timeline
          view.player.preparation = PlaybackPreparation(entry, card: AlbumPreview(book, at: 1_172_000), previous: nil)
          view.player.state = .loading
          view.player.wantsPlayback = true
        }
        if ["journal", "profile", "captions"].contains(mode) {
          try await fixtures(view, book: api.book(fixture.book))
        }
        if mode == "marks" {
          let detail = try await api.book(fixture.book)
          let marks = try await api.bookmarks(for: fixture.book)
          view.journal.index(
            marks.items,
            item: fixture.book,
            title: detail.title,
            timeline: detail.timeline,
            complete: true
          )
        }
        if mode == "discover" { view.tab = .discover }
        if ["cached-album", "cached-search", "cached-shelf"].contains(mode) {
          let book = try await api.book(fixture.book)
          if let ticket = await api.cache.startAlbum(book.id) { await api.cache.storeAlbum(book, ticket: ticket) }
          await api.cache.releaseMemory()
          if let cover = book.cover { _ = try? await view.covers.image(cover, size: 480) }
          view.online = false
          view.player.networkAvailable = false
          view.downloads.connectivity(false, permitsDownloads: true)
          await view.api.setConnectivity(false)
          if mode == "cached-shelf" { view.tab = .shelf }
          if mode == "cached-search" { view.player.book = await api.cache.album(book.id)?.book }
        }
        if mode == "offline-shelf" {
          view.online = false
          view.player.networkAvailable = false
          view.downloads.connectivity(false, permitsDownloads: true)
          await view.api.setConnectivity(false)
          view.tab = .shelf
        }
        if mode == "profile" { view.tab = .profile }
        reader = view
        if mode == "wide" {
          if let window = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            window.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
          }
        }
        if mode == "audio" {
          await SimulatorMediaCheck(covers: view.covers, cover: fixture.samples.last?.cover).run(
            site,
            login: fixture.login
          )
        }
      } catch { self.error = error.localizedDescription }
    }
    .task(id: reader != nil || mode == "login") {
      guard mode != "audio", reader != nil || mode == "login" else { return }
      // Signal only from the actual screen, not from the startup placeholder.
      // Leave a short window for image decoding, rotation and transitions.
      do {
        try await Task.sleep(for: .seconds(mode == "wide" || mode == "home" ? 3 : 2))
        try Task.checkCancellation()
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("audnext-preview-ready.txt")
        try mode.write(to: marker, atomically: true, encoding: .utf8)
      } catch {}
    }
  }

  @ViewBuilder
  private func sample(_ reader: ReaderContext) -> some View {
    switch mode {
    case "effects": EffectsPanel()
    case "speed": SpeedPanel()
    case "sleep": SleepPanel()
    case "captions": CaptionScreen()
    case "journal": NavigationStack { ListeningJournalScreen() }
    case "history": NavigationStack { ReadingHistoryScreen() }
    case "finished-history": NavigationStack { ReadingHistoryScreen(completed: true) }
    case "preferences": NavigationStack { PreferencesScreen() }
    case "playback-options": NavigationStack { PreferencesScreen(start: .player) }
    case "tools": NavigationStack { PreferencesScreen(start: .tools) }
    case "network": NavigationStack { PreferencesScreen(start: .network) }
    case "security": NavigationStack { AccountSecurityScreen() }
    case "reminders": NavigationStack { TelegramReminderScreen() }
    case "about": NavigationStack { AboutScreen() }
    case "update":
      // Pin the known 0.0.3 package only to test layout. No lookup or
      // download runs for this screenshot, including during CI.
      if let update = try? PublishedUpdate(
        documentation: Data(
          """
          {"format":1,"repository":"hicocos/AudioBooth-audnext","platform":"iphoneos","version":"0.0.3",
           "filename":"Audnext-0.0.3-unsigned.ipa","bytes":6447140,
           "sha256":"845d8c1a9f936b02e96dbae63579e44e5327c4a796350cd019546ed9e6c53297",
           "changes":["单书倍速与睡前回听。","支持字幕校时、批量选集和离线书架。"]}
          """.utf8
        )
      ) {
        UpdateScreen(update: update)
      }
    case "membership": NavigationStack { MembershipScreen() }
    case "connection": NavigationStack { ConnectionCheckScreen(item: reader.library.home?.recentlyAdded.first?.id) }
    case "marks": NavigationStack { BookmarkIndexScreen() }
    case "renewal": RenewalScreen(site: reader.site, username: "reader") { _, _ in }
    case "recovery": PasswordRecoveryScreen(site: reader.site, existing: "reader") { _ in }
    case "downloads": NavigationStack { DownloadsScreen() }
    case "local-directory":
      if let copy = reader.downloads.ordered.first {
        ChapterSheet(book: copy.book, position: 0, preferLocal: true)
      }
    case "local-album":
      if let copy = reader.downloads.ordered.first {
        NavigationStack { BookScreen(id: copy.book.id, version: copy.id) }
      }
    case "large-downloads": NavigationStack { DownloadsScreen() }.dynamicTypeSize(.accessibility1)
    case "large-choose-download":
      if let book = reader.player.book, let timeline = book.timeline {
        TrackPicker(book: book, timeline: timeline, downloading: true).dynamicTypeSize(.accessibility2)
      }
    case "choose-download", "review-tracks":
      if let book = reader.player.book, let timeline = book.timeline {
        TrackPicker(book: book, timeline: timeline, downloading: true)
      }
    case "review": DownloadBatchSheet(mode: .check, reader: reader)
    case "inspect": DownloadBatchSheet(mode: .inspect, reader: reader)
    case "storage": DownloadBatchSheet(mode: .remove, reader: reader)
    case "skip": if let item = reader.player.book?.id { SkipEditor(item: item) }
    case "queue", "favorite-queue": PlaybackQueueSheet()
    case "export": NavigationStack { RecordExportScreen() }
    case "chapters":
      if let book = reader.player.book { ChapterSheet(book: book, position: reader.player.positionMs) }
    case "repeat":
      if let current = reader.player.current, let timeline = reader.player.timeline {
        let scope = RepeatScope(
          member: current.id,
          sequence: reader.player.sequenceID,
          version: timeline.mediaVersionId,
          bounds: reader.player.range
        )
        RepeatPanel(scope: scope, chapter: reader.player.chapter, loop: nil)
      }
    case "search": NavigationStack { SearchScreen() }
    case "cached-search":
      if let book = reader.player.book { ChapterSheet(book: book, position: 0, browsing: true) }
    case "large-book":
      if let item = reader.library.home?.recentlyAdded.first {
        NavigationStack { BookScreen(id: item.id, preview: AlbumPreview(item)) }.dynamicTypeSize(.accessibility1)
      }
    case "book", "notes", "related", "intro", "cached-album":
      if let item = reader.library.home?.recentlyAdded.first {
        let tab: AlbumTab = mode == "notes" ? .bookmarks : mode == "related" ? .related : .chapters
        NavigationStack { BookScreen(id: item.id, preview: AlbumPreview(item), initialTab: tab) }
      }
    case "large": ReaderTabs().dynamicTypeSize(.accessibility2)
    case "large-home": ReaderTabs().dynamicTypeSize(.accessibility1)
    default: ReaderTabs()
    }
  }

  private func fixtures(_ reader: ReaderContext, book: BookDetail) async throws {
    let timeline = try book.checkedTimeline()
    if ["profile", "journal"].contains(mode) {
      reader.settings.dailyGoalMinutes = 30
      for count in 0..<30 where count % 5 != 3 {
        let date = Calendar.current.date(byAdding: .day, value: -count, to: Date())!
        let heard = count == 0 ? 1_172_000 : Int64((count * 17) % 58 + 3) * 60_000
        let row = DayReading(
          item: book.id,
          title: book.title,
          cover: book.cover,
          position: timeline.position(at: heard),
          chapter: timeline.chapter(at: heard)?.title,
          heard: heard,
          date: date
        )
        try reader.downloads.files.save([row], as: ListeningJournal.key(date) + ".journal.json")
      }
      await reader.journal.prepare()
    }
    if mode == "captions" {
      let words = [
        "渡轮的汽笛声渐渐远了。", "他在码头上站了很久，才拆开那封信。", "纸页上有海水的气息。", "他望向对岸，灯塔刚刚亮起。", "那是他记忆里最熟悉的一束光。", "远方的渔船次第归港。",
        "风从身后吹过，捎来一阵笑声。", "是时候回家了。",
      ]
      let lines = words.enumerated().map { index, text in
        let start = 1_155_000 + Int64(index) * 5_000
        return CaptionLine(start: start, end: start + 5_000, text: text)
      }
      let scope = CaptionScope(book: book.id, timeline: timeline, singleAt: nil)
      try await reader.captions.save(CaptionFile(scope: scope, filename: "海风来信.srt", lines: lines))
    }
  }
}

private struct PreviewStore: SecureStore {
  func read(_ key: String) throws -> Data? { nil }
  func write(_ data: Data?, for key: String) throws {}
}

private struct PreviewTransport: Transport {
  let login: Response
  let book: ReaderID
  let responses: [String: Data]
  let samples: [BookSummary]

  @MainActor
  init(
    longTitle: Bool = false,
    longIntroduction: Bool = false,
    history: Bool = false,
    extendedTracks: Bool = false
  ) throws {
    let device = ReaderID()
    let user = ReaderID()
    let fields: [String: Any] = [
      "user_id": user.description, "device": ["device_id": device.description], "transport": "web",
      "access_expires_at": "2099-01-01T00:00:00Z", "refresh_expires_at": "2099-01-02T00:00:00Z",
    ]
    let cookies =
      "\(Credentials.accessName)=\(String(repeating:"a",count:43)); Path=/api/v1; Max-Age=300; Secure; HttpOnly; SameSite=Strict, \(Credentials.refreshName)=\(String(repeating:"b",count:43)); Path=/api/v1/auth/refresh; Max-Age=3600; Secure; HttpOnly; SameSite=Strict"
    login = Response(200, data: try JSONSerialization.data(withJSONObject: fields), cookies: cookies)
    let titles = [
      longTitle ? "天光与潮汐 · 在一万二千公里海岸线上寻找归来的风" : "海风来信", "时间的山谷", "月光航线", "岛屿漫游", "风停之前", "雾中灯塔", "远山来客", "沉睡的港口",
      "一路向南", "第七封信", "秋日札记", "星野手帖",
    ]
    let authors = ["林野", "星河", "顾远", "夏至", "许白", "南舟"]
    var cards = [BookSummary]()
    var index = [String: Data]()
    let track = ReaderID()
    for (n, title) in titles.enumerated() {
      let version = ReaderID()
      let cover = Cover(path: "/api/v1/media/\(version)/covers/\(ReaderID())")
      let completed = history && n >= 7
      let readMs = n == 0 ? Int64(1_172_000) : (history ? Int64(n * 325_000) : nil)
      let card = BookSummary.Card(
        authors: [authors[n % authors.count]],
        narrators: ["江潮"],
        hasAudio: true,
        favorite: n == 0,
        completed: completed,
        progressMs: completed ? 5_400_000 : readMs,
        seriesVolume: nil
      )
      let summary = BookSummary(
        itemId: ReaderID(),
        title: title,
        availability: "available",
        mediaVersionId: version,
        durationMs: 5_400_000,
        cover: cover,
        card: card,
        authors: nil
      )
      cards.append(summary)
      let image = Self.art(n, title: title)
      if let path = cover?.path { for size in [120, 240, 360, 480] { index[path + "/\(size)"] = image } }
    }
    let lead = cards[0]
    book = lead.id
    var labels = ["第一集 · 潮汐寄来的信", "第二集 · 远方的渡轮", "第三集 · 海岸尽头"]
    if extendedTracks { labels += ["第四集 · 贝壳与旧船票", "第五集 · 灯火渐明", "第六集 · 回程"] }
    let span = Int64(5_400_000 / labels.count)
    let tracks = labels.enumerated().map { index, label in
      Track(
        trackId: index == 0 ? track : ReaderID(),
        ordinal: index + 1,
        offsetMs: Int64(index) * span,
        durationMs: span,
        label: label
      )
    }
    let layout = try Timeline(mediaVersionId: lead.mediaVersionId!, durationMs: 5_400_000, tracks: tracks)
    let detail = BookDetail(
      itemId: lead.id,
      libraryId: nil,
      bibliography: nil,
      title: lead.title,
      availability: "available",
      mediaVersionId: lead.mediaVersionId,
      durationMs: lead.durationMs,
      cover: lead.cover,
      authors: [NamedEntity(id: ReaderID(), name: "林野", volume: nil)],
      narrators: [NamedEntity(id: ReaderID(), name: "江潮", volume: nil)],
      series: [],
      tags: ["旅行", "散文"],
      description: "傍晚的渡船即将离港。一封来自旧友的信，把他带回海风吹拂的小镇。\n沿着旧航线，他重新听见了童年的潮声。"
        + (longIntroduction ? "\n第二天清晨，他在堤岸找到一只蓝色的信封。纸上只有一行小字，邀请他登上黄昏的渡船。灯塔的影子渐渐落在水面上，他终于想起了这行字属于谁。" : ""),
      favorite: true,
      permissions: .init(play: true, download: true),
      timeline: layout
    )
    let page = try JSONSerialization.jsonObject(with: Wire.encode(cards))
    let point = try JSONSerialization.jsonObject(with: Wire.encode(layout.position(at: 1_172_000)))
    let first: [String: Any] = [
      "item_id": lead.id.description, "title": lead.title, "position": point, "revision": 1,
      "preview": ["playable": true, "duration_ms": 5_400_000, "cover_url": lead.cover!.url] as [String: Any],
    ]
    func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    index["site"] = try json(
      [
        "name": "潮汐书房", "announcement": "欢迎回来", "setup_required": false, "maintenance": false,
        "web_playback": true, "web_download": true, "recent_item_sort": true, "track_favorites": true,
        "collection_tracks": true, "site_messages": true, "telegram_service": "Example_reader_bot",
      ] as [String: Any]
    )
    index["me"] = try json(
      [
        "username": "听海的人", "administrator": false,
        "limits": ["device_limit": 5, "playback_limit": 2, "sync_batch": 100],
      ] as [String: Any]
    )
    index["me/security-events"] = try json([
      ["event_id": 6, "action": "signed_in", "occurred_at": "2026-12-21T05:20:30Z"] as [String: Any],
      ["event_id": 5, "action": "email_verified", "occurred_at": "2026-12-20T03:10:00Z"] as [String: Any],
      ["event_id": 4, "action": "password_changed", "occurred_at": "2026-12-18T11:20:16Z"] as [String: Any],
    ])
    index["me/telegram"] = Data(
      """
      {"username":"Example_reader_bot","registered_at":"2026-03-02T05:50:12Z",
      "revision":4,"subscribed":true,"series":true,"announcements":true,"announcements_available":true,
      "schedule":{"lead_days":5,"days":[5,3,1,0],"hour":8,"end_hour":18}}
      """.utf8
    )
    index["me/membership-points"] = Data(
      """
      {"enabled":true,"points_per_day":3,"balance":125,"membership_status":"active",
      "membership_expires_at":"2027-02-18T10:00:00Z","items":[],
      "rewards":{"checkin_points":3,"streak_bonus":1,"listen_minutes":30,"listen_points":2,
      "weekly_bonus":5,"week_discount":5,"month_discount":8,"year_discount":10},
      "progress":{"day":"2026-12-27","checked_in":true,"streak":4,"listened_ms":1172000,
      "week":[1,2,3],"listening_claimed":false,"listening_days":3}}
      """.utf8
    )
    index["me/export"] = try json(
      [
        "state": "ready", "page_number": 1, "has_more": true, "export_id": ReaderID().description,
        "expires_at": Date.now.addingTimeInterval(3_600).ISO8601Format(), "error": NSNull(),
      ] as [String: Any]
    )
    index["libraries"] = try json([
      "items": [
        ["library_id": ReaderID().description, "name": "潮汐书房", "availability": "available"]
      ]
    ])
    index["me/notifications/summary"] = try json(["unread": 2])
    var listening = [first]
    for card in cards.dropFirst().prefix(3) {
      guard let version = card.mediaVersionId, let cover = card.cover else { continue }
      let cursor = Position(mediaVersionId: version, trackId: ReaderID(), trackMs: 45_000, bookMs: 45_000)
      listening.append([
        "item_id": card.id.description, "title": card.title, "revision": 1,
        "position": try JSONSerialization.jsonObject(with: Wire.encode(cursor)),
        "preview": ["playable": true, "duration_ms": 5_400_000, "cover_url": cover.url] as [String: Any],
      ])
    }
    index["me/continue"] = try json(["items": listening])
    index["me/library-home"] = try json(
      [
        "counts": ["readable_items": 243, "in_progress_items": 7, "completed_items": 26],
        "recently_added": page, "continue_series": [],
      ] as [String: Any]
    )
    index["items"] = try json(
      ["items": page, "current_page": 1, "total_pages": 12, "next_cursor": "more"] as [String: Any]
    )
    if history {
      for state in [CatalogFilter.Listening.inProgress, .completed] {
        let matches = cards.filter { $0.card?.completed == (state == .completed) }
        index["items/\(state.rawValue)"] = try Wire.encode(["items": matches])
      }
    }
    let parts = layout.tracks.map { track in
      let resource = ReaderID()
      let hash = Wire.digest(Data(track.id.description.utf8))
      return DownloadFile(
        resourceId: resource,
        trackIds: [track.id],
        url: "/api/v1/media/\(layout.mediaVersionId)/downloads/\(resource)",
        contentType: "audio/mpeg",
        lengthBytes: Int64(28_230_000 + 766_240 * track.ordinal) / (extendedTracks ? 2 : 1),
        etag: "\"\(hash)\"",
        sha256: hash
      )
    }
    let manifest = DownloadManifest(
      itemId: lead.id,
      mediaVersionId: layout.mediaVersionId,
      timeline: layout,
      offlineValidUntil: Date().addingTimeInterval(7 * 86_400),
      files: parts
    )
    index["items/\(lead.id)/media-versions/\(layout.mediaVersionId)/download"] = try Wire.encode(manifest)
    index["items/\(lead.id)"] = try Wire.encode(detail)
    index["items/\(lead.id)/progress"] = try json(first)
    index["items/\(lead.id)/completion"] = try json(
      ["item_id": lead.id.description, "revision": 1, "completed": false] as [String: Any]
    )
    let note = Bookmark(
      bookmarkId: ReaderID(),
      itemId: lead.id,
      revision: 1,
      position: layout.position(at: 875_000),
      note: "信封里藏着一张旧船票。",
      updatedAt: Date(timeIntervalSince1970: 1_770_000_000)
    )
    index["items/\(lead.id)/bookmarks"] = try Wire.encode(["items": [note]])
    responses = index
    samples = cards
  }

  func saveDownloads(in storage: DeviceFiles) throws {
    for (i, card) in samples.prefix(4).enumerated() {
      let version = card.mediaVersionId!
      if i == 0, let detailData = responses["items/\(card.id)"],
        let manifestData = responses["items/\(card.id)/media-versions/\(version)/download"]
      {
        let detail = try Wire.decode(BookDetail.self, from: detailData)
        let manifest = try Wire.decode(DownloadManifest.self, from: manifestData)
        let plan = try DownloadSelection([1, 2], ready: [1], manifest: manifest)
        let copy = OfflineBook(
          book: detail,
          manifest: manifest,
          checkedAt: Date(),
          status: .incomplete,
          downloaded: manifest.files[0].lengthBytes + 4_500_000,
          total: try manifest.validate(for: detail),
          selection: plan
        )
        try storage.save(copy, as: copy.file)
        if let path = card.cover?.path, let picture = responses[path + "/480"] {
          try storage.save(picture, as: copy.coverFile)
        }
        continue
      }
      let track = Track(trackId: ReaderID(), ordinal: 1, offsetMs: 0, durationMs: 5_400_000, label: card.title)
      let timeline = try Timeline(mediaVersionId: version, durationMs: 5_400_000, tracks: [track])
      let detail = BookDetail(
        itemId: card.id,
        libraryId: nil,
        bibliography: nil,
        title: card.title,
        availability: "available",
        mediaVersionId: version,
        durationMs: 5_400_000,
        cover: card.cover,
        authors: [],
        narrators: [],
        series: [],
        tags: [],
        description: nil,
        favorite: false,
        permissions: .init(play: true, download: true),
        timeline: timeline
      )
      let fake = Wire.digest(Data("cover-only".utf8))
      let file = ReaderID()
      let bytes = Int64(82_000_000 + 12_056_000 * i)
      let entry = DownloadFile(
        resourceId: file,
        trackIds: [track.id],
        url: "/api/v1/media/\(version)/downloads/\(file)",
        contentType: "audio/mpeg",
        lengthBytes: bytes,
        etag: "\"\(fake)\"",
        sha256: fake
      )
      let grant = DownloadManifest(
        itemId: card.id,
        mediaVersionId: version,
        timeline: timeline,
        offlineValidUntil: Date().addingTimeInterval(86_400 * (i == 2 ? 2 : 10)),
        files: [entry]
      )
      let copy = OfflineBook(
        book: detail,
        manifest: grant,
        checkedAt: Date().addingTimeInterval(Double(-i * 60)),
        status: i == 1 ? .incomplete : .ready,
        downloaded: i == 1 ? bytes * 3 / 5 : bytes,
        total: bytes
      )
      try storage.save(copy, as: copy.file)
      if let path = card.cover?.path, let picture = responses[path + "/480"] {
        try storage.save(picture, as: copy.coverFile)
      }
    }
  }

  func send(_ request: URLRequest) async throws -> Response {
    let path = String((request.url?.path ?? "").dropFirst("/api/v1/".count))
    if path == "items", let url = request.url,
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let state = query.first(where: { $0.name == "listening" })?.value,
      let data = responses["items/\(state)"]
    {
      return Response(200, data: data)
    }
    guard let data = responses[path] else { return Response(404) }
    return Response(200, data: data)
  }

  @MainActor
  private static func art(_ index: Int, title: String) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let frame = CGRect(x: 0, y: 0, width: 480, height: 560)
    return UIGraphicsImageRenderer(bounds: frame, format: format).jpegData(withCompressionQuality: 0.9) { canvas in
      let hue = [0.53, 0.09, 0.65, 0.4, 0.01, 0.57][index % 6]
      UIColor(hue: hue, saturation: 0.56, brightness: 0.67, alpha: 1).setFill()
      canvas.fill(frame)
      UIColor(red: 1, green: 0.88, blue: 0.64, alpha: 1).setFill()
      canvas.cgContext.fillEllipse(in: CGRect(x: 306, y: 76, width: 112, height: 112))
      for i in 0..<4 {
        let layer = UIBezierPath()
        let y = CGFloat(238 + i * 66)
        layer.move(to: CGPoint(x: 0, y: 560))
        for j in 0...10 {
          let wave = CGFloat(sin(Double(j) * .pi / 5 + Double(i) + Double(index)))
          layer.addLine(to: CGPoint(x: CGFloat(j * 48), y: y + wave * 56))
        }
        layer.addLine(to: CGPoint(x: 480, y: 560))
        layer.close()
        UIColor(hue: hue, saturation: 0.55, brightness: 0.48 - 0.06 * Double(i), alpha: 0.9).setFill()
        layer.fill()
      }
      let name: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 58, weight: .semibold), .foregroundColor: UIColor.white,
      ]
      (title as NSString).draw(at: CGPoint(x: 44, y: 400), withAttributes: name)
      let number: [NSAttributedString.Key: Any] = [
        .font: UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .light), .foregroundColor: UIColor.white,
      ]
      ("AUDNEXT   /   0\(index+1)" as NSString).draw(at: CGPoint(x: 44, y: 60), withAttributes: number)
    }
  }
}
#endif
