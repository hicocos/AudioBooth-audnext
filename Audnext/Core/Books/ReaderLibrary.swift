import Foundation
import Observation

@MainActor @Observable
final class ReaderLibrary {
  let api: ReaderAPI
  var rules: SiteRules
  var account: Account?
  let cache: LibraryCache
  private let settings: ReaderSettings
  var selectedLibrary: ReaderID? {
    didSet {
      guard oldValue != selectedLibrary else { return }
      settings.library = selectedLibrary
      invalidateHome()
    }
  }
  private(set) var cacheRevision = ReaderID()
  private(set) var previewReset = ReaderID()
  func clearedPreviews() {
    cacheRevision = ReaderID()
    previewReset = ReaderID()
    if isPreview {
      home = nil
      isPreview = false
    }
  }
  private(set) var restrictions = ReaderID()
  private(set) var deniedBooks: [ReaderID: ReaderID] = [:]
  func deny(_ id: ReaderID) {
    deniedBooks[id] = ReaderID()
    cacheRevision = ReaderID()
    favorites[id] = nil
  }

  private(set) var isPreview = false
  @ObservationIgnored var dropArtwork: (@MainActor () -> Void)?
  @ObservationIgnored var warm: (@MainActor ([Cover]) -> Void)?
  @ObservationIgnored private var homeTask: Task<Void, Never>?
  @ObservationIgnored private var homeDate: ContinuousClock.Instant?
  @ObservationIgnored private var closed = false
  private(set) var libraries: [Library] = []
  private(set) var home: LibraryHome?
  let listening = PageStore<ContinuingBook>()
  private(set) var loadingHome = false
  private(set) var homeError: String?
  private(set) var librariesError: String?
  private(set) var favorites: [ReaderID: Bool] = [:]
  private(set) var changing: Set<CollectionMember> = []
  var changes = 0
  @ObservationIgnored var trackChange: (@MainActor (Bool, ReaderID, ReaderID) -> Void)?
  var tracksChanged = 0
  var collectionsChanged = 0
  @ObservationIgnored private var homeRequest = ReaderID()
  @ObservationIgnored private var libraryRequest = ReaderID()

  init(api: ReaderAPI, rules: SiteRules, settings: ReaderSettings) {
    self.api = api
    self.rules = rules
    self.settings = settings
    selectedLibrary = settings.library
    cache = api.cache
  }

  var canSwitchLibrary: Bool { libraries.count > 1 }

  var libraryName: String {
    if libraries.count == 1, let only = libraries.first { return only.name }
    return libraries.first { $0.id == selectedLibrary }?.name ?? "全部书库"
  }

  func reloadLibraries() async {
    guard !closed else { return }
    let request = ReaderID()
    libraryRequest = request
    do {
      let list = try await api.libraries()
      try Task.checkCancellation()
      guard !closed, libraryRequest == request else { return }
      libraries = list
      if let selectedLibrary, !list.contains(where: { $0.id == selectedLibrary }) {
        self.selectedLibrary = nil
      }
      librariesError = nil
    } catch {
      guard !closed, !Task.isCancelled, libraryRequest == request else { return }
      librariesError = ReaderError.message(error)
      if (error as? ReaderError)?.removesPreview == true {
        libraries = []
        await restrict(error)
      }
    }
  }

  func suspendRemoteReads() {
    libraryRequest = ReaderID()
    stopHomeRead()
    listening.cancelRead()
  }

  private func stopHomeRead() {
    homeRequest = ReaderID()
    homeTask?.cancel()
    homeTask = nil
    homeDate = nil
    loadingHome = false
  }

  func invalidateHome() {
    stopHomeRead()
    home = nil
    homeError = nil
    isPreview = false
    listening.clear()
  }

  /// Invalidate both halves of the home request on a permissions failure.
  /// A late success from the other endpoint must not refill the disk cache.
  func restrict(_ error: Error) async {
    guard !closed else { return }
    invalidateHome()
    homeError = ReaderError.message(error)
    restrictions = ReaderID()
    dropArtwork?()
    await cache.clear()
    clearedPreviews()
  }

  func close() async {
    closed = true
    invalidateHome()
    await cache.clear(closing: true)
  }

  /// Independent lifetime lets a fast tab switch reuse the first load.
  func reloadHome(force: Bool = false) async {
    guard !closed else { return }
    if !force {
      if let homeTask { await homeTask.value; return }
      if let homeDate, homeDate.duration(to: .now) < .seconds(30), listening.problem == nil { return }
    }
    homeTask?.cancel()
    let id = ReaderID()
    homeRequest = id
    loadingHome = true
    homeError = nil
    let task = Task { [weak self] in
      guard let self else { return }
      defer {
        if homeRequest == id { loadingHome = false; homeTask = nil }
      }
      let library = selectedLibrary
      let reset = previewReset
      async let recent: Void = loadRecent()
      async let feed = api.home(library: library)
      if home == nil, let saved = await cache.preview(library), homeRequest == id,
        previewReset == reset, !Task.isCancelled
      {
        home = saved.display
        isPreview = true
      }
      do {
        let overview = try await feed
        guard !Task.isCancelled, homeRequest == id else { return }
        home = overview
        isPreview = false
        homeDate = .now
        warm?(overview.recentlyAdded.prefix(4).compactMap(\.cover))
        await cache.store(HomePreview(overview, library: library))
      } catch {
        guard !Task.isCancelled, homeRequest == id else { return }
        homeError = ReaderError.message(error)
        homeDate = nil
        if (error as? ReaderError)?.removesPreview == true {
          await restrict(error)
        }
      }
      await recent
    }
    homeTask = task
    await task.value
  }

  func loadRecent(reset: Bool = false, more: Bool = false) async {
    guard !closed else { return }
    let library = selectedLibrary
    let token = homeRequest
    var denied: ReaderError?
    await listening.load(more: more, reset: reset) { [api] cursor in
      do { return try await api.continuing(library: library, cursor: cursor) } catch let failure as ReaderError
        where failure.removesPreview
      {
        denied = failure
        throw failure
      }
    }
    if let denied, !Task.isCancelled, token == homeRequest, library == selectedLibrary {
      await restrict(denied)
    }
  }

  func setFavorite(_ value: Bool, item: ReaderID) async throws {
    let key = CollectionMember(item)
    guard changing.insert(key).inserted else { return }
    defer { changing.remove(key) }
    try await api.setFavorite(value, item: item)
    favorites[item] = value
    changes += 1
  }

  func refreshFavorite(_ detail: BookDetail) {
    if !changing.contains(CollectionMember(detail.id)) { favorites[detail.id] = detail.favorite }
  }

  func setTrackFavorite(_ value: Bool, item: ReaderID, track: ReaderID) async throws {
    let key = CollectionMember(item, track: track)
    guard changing.insert(key).inserted else { return }
    defer { changing.remove(key) }
    try await api.setTrackFavorite(value, item: item, track: track)
    tracksChanged += 1
    trackChange?(value, item, track)
  }
}

/// Presentation only. A local session can precede its first server receipt.
/// Read the live clock in the card so the whole home page need not refresh
/// on every player time observation.
struct HomeResume: Identifiable, Sendable {
  let id: ReaderID
  let version: ReaderID
  let title: String
  let cover: Cover?
  let duration: Int64?
  let playable: Bool
  let savedMs: Int64?
  let resumeList: SavedPlaybackQueue?
  var live: Bool { savedMs == nil }

  /// Keep the live entry stable, then the most recent page in server order.
  /// Swiping reads these value types only. It never changes a playback cursor.
  @MainActor static func cards(library: ReaderID?, player: ReaderPlayer, recent: [ContinuingBook]) -> [Self] {
    var result = [Self]()
    var seen = Set<ReaderID>()
    if let live = Self(library: library, player: player, recent: nil) {
      result.append(live)
      seen.insert(live.id)
    }
    for candidate in recent where !candidate.id.isEmpty && !candidate.title.isEmpty {
      if seen.insert(candidate.id).inserted,
        let value = Self(library: library, player: player, recent: candidate, preferLive: false)
      {
        result.append(value)
        if result.count >= 24 { break }
      }
    }
    return result
  }

  @MainActor init?(library: ReaderID?, player: ReaderPlayer, recent: ContinuingBook?, preferLive: Bool = true) {
    if preferLive, let book = player.book, let timeline = player.timeline, book.id == player.current?.itemId,
      book.mediaVersionId == timeline.mediaVersionId, book.canPlay,
      player.hasSession || (player.state == .paused && player.resumeChoice == nil),
      library == nil || library == book.libraryId
    {
      id = book.id
      version = timeline.mediaVersionId
      title = book.title
      cover = book.cover
      duration = timeline.durationMs
      playable = true
      savedMs = nil
      resumeList = nil
    } else if let recent {
      id = recent.id
      version = recent.position.mediaVersionId
      title = recent.title
      cover = recent.preview?.cover
      duration = recent.preview?.durationMs
      playable = recent.preview?.playable != false
      savedMs = recent.position.bookMs
      if player.current == nil, let saved = player.savedQueue, saved.matches(recent),
        saved.current.download == nil || player.downloads?.localMatch(saved.current) != nil,
        !player.progress.branches.values.contains(where: { $0.lease.itemId == recent.id && $0.conflict != nil })
      {
        resumeList = saved
      } else {
        resumeList = nil
      }
    } else {
      return nil
    }
  }

  @MainActor func isCurrent(_ player: ReaderPlayer) -> Bool {
    player.current?.itemId == id && player.book?.id == id && player.timeline?.mediaVersionId == version
      && (player.hasSession || player.state == .paused)
  }
}
