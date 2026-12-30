import Foundation
import Observation

@Observable @MainActor
final class ReaderSettings {
  private let key: String
  private let store: UserDefaults
  private var captionVersions: [String] { didSet { store.set(captionVersions, forKey: key + "captionVersions") } }

  func singleCaptions(_ version: ReaderID) -> Bool { captionVersions.contains(version.description) }
  func setSingleCaptions(_ single: Bool, version: ReaderID) {
    captionVersions.removeAll { $0 == version.description }
    if single { captionVersions.insert(version.description, at: 0) }
  }

  static let rewindOptions = [0, 3, 5, 10, 15, 30]
  static let fadeOptions = [0, 10, 30, 60, 120]
  static let captionSizes = [15, 17, 19, 21, 24, 28, 32]
  static let goals = [0, 10, 15, 20, 30, 45, 60, 90, 120]
  private var titleSpeeds: [String: Double] {
    didSet { store.set(titleSpeeds, forKey: key + "titleSpeeds") }
  }

  func customSpeed(for item: ReaderID) -> Double? {
    guard let value = titleSpeeds[item.description], (0.5...3).contains(value) else { return nil }
    return value
  }

  func setCustomSpeed(_ value: Double?, for item: ReaderID) {
    guard value == nil || (0.5...3).contains(value ?? 0) else { return }
    titleSpeeds[item.description] = value
  }

  var rewindSeconds: Int { didSet { store.set(rewindSeconds, forKey: key + "rewindSeconds") } }
  var lastTimerMinutes: Int { didSet { store.set(lastTimerMinutes, forKey: key + "lastTimerMinutes") } }
  var fadeSeconds: Int { didSet { store.set(fadeSeconds, forKey: key + "fadeSeconds") } }
  var rememberBedtime: Bool { didSet { store.set(rememberBedtime, forKey: key + "rememberBedtime") } }
  var markCompleted: Bool { didSet { store.set(markCompleted, forKey: key + "markCompleted") } }
  var automaticNext: Bool { didSet { store.set(automaticNext, forKey: key + "automaticNext") } }
  var coverGestures: Bool { didSet { store.set(coverGestures, forKey: key + "coverGestures") } }
  var showRemaining: Bool { didSet { store.set(showRemaining, forKey: key + "showRemaining") } }
  var nightPlayer: Bool { didSet { store.set(nightPlayer, forKey: key + "nightPlayer") } }
  var captionAwake: Bool { didSet { store.set(captionAwake, forKey: key + "captionAwake") } }
  var captionSize: Int { didSet { store.set(captionSize, forKey: key + "captionSize") } }
  var dailyGoalMinutes: Int { didSet { store.set(dailyGoalMinutes, forKey: key + "dailyGoalMinutes") } }

  private var searches: [String: [String]] { didSet { store.set(searches, forKey: key + "searches") } }
  var rememberSearches: Bool {
    didSet {
      store.set(rememberSearches, forKey: key + "rememberSearches")
      if !rememberSearches { searches = [:] }
    }
  }

  var shortcuts: [String] { didSet { store.set(shortcuts, forKey: key + "shortcuts") } }
  var library: ReaderID? { didSet { store.set(library?.description, forKey: key + "library") } }
  var browseSort: CatalogFilter.Sort { didSet { store.set(browseSort.rawValue, forKey: key + "browseSort") } }
  var announcementSeen: String { didSet { store.set(announcementSeen, forKey: key + "announcementSeen") } }
  var accent: ReaderAccent {
    didSet {
      store.set(accent.rawValue, forKey: key + "accent")
      // Keep the old two-color preference meaningful on a downgrade.
      if accent == .forest || accent == .ocean { store.set(accent == .ocean, forKey: key + "blueAccent") }
    }
  }
  var blueAccent: Bool {
    get { accent == .ocean }
    set { accent = newValue ? .ocean : .forest }
  }
  var followCover: Bool { didSet { store.set(followCover, forKey: key + "followCover") } }
  var trueBlack: Bool { didSet { store.set(trueBlack, forKey: key + "trueBlack") } }
  var glassPattern: GlassPattern { didSet { store.set(glassPattern.rawValue, forKey: key + "glassPattern") } }
  var soundLight: Bool { didSet { store.set(soundLight, forKey: key + "soundLight") } }
  var glass: Bool { didSet { store.set(glass, forKey: key + "glass") } }
  var finishChapter: Bool { didSet { store.set(finishChapter, forKey: key + "finishChapter") } }
  var mixAudio: Bool { didSet { store.set(mixAudio, forKey: key + "mixAudio") } }
  var preset: SoundPreset { didSet { store.set(preset.rawValue, forKey: key + "preset") } }
  var fastPace: Bool { didSet { store.set(fastPace, forKey: key + "fastPace") } }
  var reduceMotion: Bool { didSet { store.set(reduceMotion, forKey: key + "reduceMotion") } }
  var showList: Bool { didSet { store.set(showList, forKey: key + "showList") } }
  var speed: Double { didSet { store.set(speed, forKey: key + "speed") } }
  // A zero backward override follows the existing shared interval, so an
  // upgrade preserves both buttons without writing any new defaults.
  var backOverride: Int64 { didSet { store.set(Int(backOverride), forKey: key + "backOverride") } }
  var backStep: Int64 { backOverride > 0 ? backOverride : step }
  var remoteSkips: Bool { didSet { store.set(remoteSkips, forKey: key + "remoteSkips") } }
  var resumeOnOpen: Bool { didSet { store.set(resumeOnOpen, forKey: key + "resumeOnOpen") } }
  var showSeekUndo: Bool { didSet { store.set(showSeekUndo, forKey: key + "showSeekUndo") } }
  var systemBookmarks: Bool { didSet { store.set(systemBookmarks, forKey: key + "systemBookmarks") } }
  var quickBookmark: Bool { didSet { store.set(quickBookmark, forKey: key + "quickBookmark") } }
  var step: Int64 { didSet { store.set(Int(step), forKey: key + "step") } }
  var preference: PlaybackPreference { didSet { store.set(preference.rawValue, forKey: key + "playback") } }
  var wifiOnly: Bool { didSet { store.set(wifiOnly, forKey: key + "wifiOnly") } }
  var downloadSort: DownloadSort { didSet { store.set(downloadSort.rawValue, forKey: key + "downloadSort") } }
  var preferDownloaded: Bool { didSet { store.set(preferDownloaded, forKey: key + "preferDownloaded") } }
  var switchOnDisconnect: Bool { didSet { store.set(switchOnDisconnect, forKey: key + "switchOffline") } }
  var showBookTime: Bool { didSet { store.set(showBookTime, forKey: key + "whole") } }
  var privateLockScreen: Bool { didSet { store.set(privateLockScreen, forKey: key + "privateLockScreen") } }
  var theme: String { didSet { store.set(theme, forKey: key + "theme") } }
  var textPercent: Int { didSet { store.set(textPercent, forKey: key + "textPercent") } }

  init(scope: String, store: UserDefaults = .standard) {
    self.store = store
    key = scope + "."
    downloadSort = DownloadSort(rawValue: store.string(forKey: key + "downloadSort") ?? "") ?? .recent
    titleSpeeds = store.dictionary(forKey: key + "titleSpeeds") as? [String: Double] ?? [:]
    let rewind = store.integer(forKey: key + "rewindSeconds")
    let timer = store.integer(forKey: key + "lastTimerMinutes")
    let fade = store.integer(forKey: key + "fadeSeconds")
    let size = store.integer(forKey: key + "captionSize")
    let goal = store.integer(forKey: key + "dailyGoalMinutes")
    rewindSeconds = Self.rewindOptions.contains(rewind) ? rewind : 0
    lastTimerMinutes = (1...360).contains(timer) ? timer : 30
    fadeSeconds = Self.fadeOptions.contains(fade) ? fade : 0
    rememberBedtime = store.object(forKey: key + "rememberBedtime") as? Bool ?? true
    markCompleted = store.object(forKey: key + "markCompleted") as? Bool ?? true
    automaticNext = store.object(forKey: key + "automaticNext") as? Bool ?? true
    coverGestures = store.object(forKey: key + "coverGestures") as? Bool ?? true
    showRemaining = store.object(forKey: key + "showRemaining") as? Bool ?? true
    nightPlayer = store.object(forKey: key + "nightPlayer") as? Bool ?? false
    captionAwake = store.object(forKey: key + "captionAwake") as? Bool ?? false
    captionSize = Self.captionSizes.contains(size) ? size : 19
    dailyGoalMinutes = Self.goals.contains(goal) ? goal : 0
    captionVersions = store.stringArray(forKey: key + "captionVersions") ?? []
    rememberSearches = store.object(forKey: key + "rememberSearches") as? Bool ?? true
    searches = store.dictionary(forKey: key + "searches") as? [String: [String]] ?? [:]
    shortcuts = store.stringArray(forKey: key + "shortcuts") ?? ["favorites", "lists", "marks", "history"]
    library = store.string(forKey: key + "library").flatMap(ReaderID.init)
    browseSort =
      CatalogFilter.Sort(rawValue: store.string(forKey: key + "browseSort") ?? "") == .recent ? .recent : .title
    announcementSeen = store.string(forKey: key + "announcementSeen") ?? ""
    accent =
      ReaderAccent(rawValue: store.string(forKey: key + "accent") ?? "")
      ?? (store.bool(forKey: key + "blueAccent") ? .ocean : .forest)
    glassPattern = GlassPattern(rawValue: store.string(forKey: key + "glassPattern") ?? "") ?? .grid
    trueBlack = store.bool(forKey: key + "trueBlack")
    followCover = store.object(forKey: key + "followCover") as? Bool ?? true
    soundLight = store.object(forKey: key + "soundLight") as? Bool ?? true
    glass = store.object(forKey: key + "glass") as? Bool ?? true
    finishChapter = store.bool(forKey: key + "finishChapter")
    mixAudio = store.bool(forKey: key + "mixAudio")
    preset = SoundPreset(rawValue: store.integer(forKey: key + "preset")) ?? .original
    fastPace = store.bool(forKey: key + "fastPace")
    reduceMotion = store.bool(forKey: key + "reduceMotion")
    showList = store.bool(forKey: key + "showList")
    let saved = store.double(forKey: key + "speed")
    speed = (0.5...3).contains(saved) ? saved : 1
    let back = store.integer(forKey: key + "backOverride")
    backOverride = [5000, 10000, 15000, 30000, 60000].contains(back) ? Int64(back) : 0
    remoteSkips = store.bool(forKey: key + "remoteSkips")
    resumeOnOpen = store.object(forKey: key + "resumeOnOpen") as? Bool ?? true
    showSeekUndo = store.bool(forKey: key + "showSeekUndo")
    systemBookmarks = store.bool(forKey: key + "systemBookmarks")
    quickBookmark = store.bool(forKey: key + "quickBookmark")
    let jump = store.integer(forKey: key + "step")
    step = [5000, 10000, 15000, 30000, 60000].contains(jump) ? Int64(jump) : 15000
    preference = PlaybackPreference(rawValue: store.string(forKey: key + "playback") ?? "") ?? .automatic
    wifiOnly = store.bool(forKey: key + "wifiOnly")
    preferDownloaded = store.bool(forKey: key + "preferDownloaded")
    switchOnDisconnect = store.object(forKey: key + "switchOffline") as? Bool ?? true
    showBookTime = store.bool(forKey: key + "whole")
    privateLockScreen = store.bool(forKey: key + "privateLockScreen")
    let savedTheme = store.string(forKey: key + "theme") ?? "system"
    theme = AccountAppearance.themes.contains(savedTheme) ? savedTheme : "system"
    let percent = store.integer(forKey: key + "textPercent")
    textPercent = (80...150).contains(percent) ? percent : 100
  }
}

/// Only the two settings shared by the website and Android are portable.
/// Colors, night mode, motion preferences and playback remain per device.
struct AccountAppearance: Codable, Equatable, Sendable {
  static let themes = ["system", "light", "dark"]
  let theme: String
  let fontSize: Int
  var valid: Bool { Self.themes.contains(theme) && (80...150).contains(fontSize) }
}

extension ReaderSettings {
  var appearance: AccountAppearance { .init(theme: theme, fontSize: textPercent) }

  func apply(_ value: AccountAppearance, replacing previous: AccountAppearance) throws {
    guard value.valid else { throw ReaderError.invalidResponse }
    guard previous == appearance else { throw ReaderError.explanation("本机外观已调整，请重新读取。") }
    theme = value.theme
    textPercent = value.fontSize
  }
}

extension ReaderAPI {
  func readAppearance() async throws -> AccountAppearance {
    let value = try await account()
    guard let current = value.preferences, current.valid else {
      throw ReaderError.explanation("站点没有提供可使用的外观设置。")
    }
    return current
  }

  func saveAppearance(_ value: AccountAppearance) async throws {
    guard value.valid else { throw ReaderError.invalidResponse }
    let result: AccountAppearance = try await send(Request(.put, "me/preferences", body: Wire.encode(value)))
    guard result == value else { throw ReaderError.invalidResponse }
  }
}

struct LibrarySearch: Hashable, Sendable {
  let library: ReaderID?
  let text: String
  let local: Bool

  init?(_ term: String, in library: ReaderID?, local: Bool = false) {
    let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...128).contains(value.count), !value.contains("://"), !value.contains("/app/"),
      !value.lowercased().hasPrefix("www."),
      !value.contains(where: { $0.isNewline || $0.isASCII && $0.asciiValue == 0 })
    else { return nil }
    self.library = library
    self.local = local
    text = value
  }
}

extension ReaderSettings {
  private func searchScope(_ library: ReaderID?, local: Bool) -> String {
    (local ? "local-" : "") + (library?.description ?? "*")
  }

  func recentSearches(in library: ReaderID?, local: Bool = false) -> [String] {
    searches[searchScope(library, local: local)] ?? []
  }

  func remember(_ search: LibrarySearch?) {
    guard let search, rememberSearches else { return }
    let key = searchScope(search.library, local: search.local)
    let remaining = recentSearches(in: search.library, local: search.local).filter {
      $0.localizedCaseInsensitiveCompare(search.text) != .orderedSame
    }
    let updated = [search.text] + remaining.prefix(11)
    if searches[key] != updated { searches[key] = updated }
  }

  func removeSearch(_ term: String? = nil, in library: ReaderID?, local: Bool = false) {
    let key = searchScope(library, local: local)
    if let term { searches[key]?.removeAll { $0 == term } } else { searches[key] = nil }
  }
}
