import Foundation
import Observation

@Observable @MainActor
final class ReaderSettings {
  private let key: String
  private let store: UserDefaults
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
