import Foundation
import Observation

@MainActor @Observable
final class ReaderLibrary {
  let api: ReaderAPI
  var rules: SiteRules
  var account: Account?
  var selectedLibrary: ReaderID?
  private(set) var libraries: [Library] = []
  private(set) var home: LibraryHome?
  let listening = PageStore<ContinuingBook>()
  private(set) var loadingHome = false
  private(set) var homeError: String?
  private(set) var librariesError: String?
  private(set) var favorites: [ReaderID: Bool] = [:]
  private(set) var changing: Set<CollectionMember> = []
  var changes = 0
  var tracksChanged = 0
  var collectionsChanged = 0
  @ObservationIgnored private var homeRequest = ReaderID()
  @ObservationIgnored private var loadedLibrary: ReaderID?

  init(api: ReaderAPI, rules: SiteRules) {
    self.api = api
    self.rules = rules
  }

  var libraryName: String { libraries.first { $0.id == selectedLibrary }?.name ?? "全部书库" }

  func reloadLibraries() async {
    do {
      let list = try await api.libraries()
      try Task.checkCancellation()
      libraries = list
      if let selectedLibrary, !list.contains(where: { $0.id == selectedLibrary }) {
        self.selectedLibrary = nil
      }
      librariesError = nil
    } catch {
      if !Task.isCancelled { librariesError = ReaderError.message(error) }
    }
  }

  func reloadHome() async {
    let id = ReaderID()
    let library = selectedLibrary
    let reset = library != loadedLibrary
    if reset { home = nil }
    loadedLibrary = library
    homeRequest = id
    homeError = nil
    loadingHome = true
    defer { if homeRequest == id { loadingHome = false } }
    async let feed = api.home(library: library)
    async let recent: Void = loadRecent(reset: reset)
    do {
      let snapshot = try await feed
      try Task.checkCancellation()
      guard homeRequest == id, library == selectedLibrary else { return }
      home = snapshot
    } catch {
      if homeRequest == id && !Task.isCancelled { homeError = ReaderError.message(error) }
    }
    await recent
  }

  func loadRecent(reset: Bool = false, more: Bool = false) async {
    let library = selectedLibrary
    await listening.load(more: more, reset: reset) { [api] cursor in
      try await api.continuing(library: library, cursor: cursor)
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
  }
}
