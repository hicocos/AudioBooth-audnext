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

  var shortcuts: [String] { didSet { store.set(shortcuts, forKey: key + "shortcuts") } }
  var library: ReaderID? { didSet { store.set(library?.description, forKey: key + "library") } }
  var browseSort: CatalogFilter.Sort { didSet { store.set(browseSort.rawValue, forKey: key + "browseSort") } }
  var announcementSeen: String { didSet { store.set(announcementSeen, forKey: key + "announcementSeen") } }
  var blueAccent: Bool { didSet { store.set(blueAccent, forKey: key + "blueAccent") } }
  var glass: Bool { didSet { store.set(glass, forKey: key + "glass") } }
  var finishChapter: Bool { didSet { store.set(finishChapter, forKey: key + "finishChapter") } }
  var mixAudio: Bool { didSet { store.set(mixAudio, forKey: key + "mixAudio") } }
  var preset: SoundPreset { didSet { store.set(preset.rawValue, forKey: key + "preset") } }
  var fastPace: Bool { didSet { store.set(fastPace, forKey: key + "fastPace") } }
  var reduceMotion: Bool { didSet { store.set(reduceMotion, forKey: key + "reduceMotion") } }
  var showList: Bool { didSet { store.set(showList, forKey: key + "showList") } }
  var speed: Double { didSet { store.set(speed, forKey: key + "speed") } }
  var step: Int64 { didSet { store.set(Int(step), forKey: key + "step") } }
  var preference: PlaybackPreference { didSet { store.set(preference.rawValue, forKey: key + "playback") } }
  var wifiOnly: Bool { didSet { store.set(wifiOnly, forKey: key + "wifiOnly") } }
  var preferDownloaded: Bool { didSet { store.set(preferDownloaded, forKey: key + "preferDownloaded") } }
  var switchOnDisconnect: Bool { didSet { store.set(switchOnDisconnect, forKey: key + "switchOffline") } }
  var showBookTime: Bool { didSet { store.set(showBookTime, forKey: key + "whole") } }
  var privateLockScreen: Bool { didSet { store.set(privateLockScreen, forKey: key + "privateLockScreen") } }
  var theme: String { didSet { store.set(theme, forKey: key + "theme") } }

  init(scope: String, store: UserDefaults = .standard) {
    self.store = store
    key = scope + "."
    captionVersions = store.stringArray(forKey: key + "captionVersions") ?? []
    shortcuts = store.stringArray(forKey: key + "shortcuts") ?? ["favorites", "lists", "marks", "history"]
    library = store.string(forKey: key + "library").flatMap(ReaderID.init)
    browseSort =
      CatalogFilter.Sort(rawValue: store.string(forKey: key + "browseSort") ?? "") == .recent ? .recent : .title
    announcementSeen = store.string(forKey: key + "announcementSeen") ?? ""
    blueAccent = store.bool(forKey: key + "blueAccent")
    glass = store.object(forKey: key + "glass") as? Bool ?? true
    finishChapter = store.bool(forKey: key + "finishChapter")
    mixAudio = store.bool(forKey: key + "mixAudio")
    preset = SoundPreset(rawValue: store.integer(forKey: key + "preset")) ?? .original
    fastPace = store.bool(forKey: key + "fastPace")
    reduceMotion = store.bool(forKey: key + "reduceMotion")
    showList = store.bool(forKey: key + "showList")
    let saved = store.double(forKey: key + "speed")
    speed = (0.5...3).contains(saved) ? saved : 1
    let jump = store.integer(forKey: key + "step")
    step = [5000, 10000, 15000, 30000, 60000].contains(jump) ? Int64(jump) : 15000
    preference = PlaybackPreference(rawValue: store.string(forKey: key + "playback") ?? "") ?? .automatic
    wifiOnly = store.bool(forKey: key + "wifiOnly")
    preferDownloaded = store.bool(forKey: key + "preferDownloaded")
    switchOnDisconnect = store.object(forKey: key + "switchOffline") as? Bool ?? true
    showBookTime = store.bool(forKey: key + "whole")
    privateLockScreen = store.bool(forKey: key + "privateLockScreen")
    theme = store.string(forKey: key + "theme") ?? "system"
  }
}
