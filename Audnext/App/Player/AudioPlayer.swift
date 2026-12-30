// Adapted from AudioBooth/Screens/BookPlayer/AudioPlayer.swift under MPL 2.0.
// This Source Code Form is subject to the terms of the Mozilla Public License,
// v. 2.0. If a copy of the MPL was not distributed with this file, You can
// obtain one at https://mozilla.org/MPL/2.0/.
@preconcurrency import AVFoundation
import Foundation

/// Only enqueue a resource after the server authorizes it. A new selection
/// can invalidate the preceding HLS fragments, so the book clock, rather than
/// AVQueuePlayer's default automatic advance, controls transitions.
@MainActor
final class AudioPlayer: AudioOutput {
  var event: ((ReaderID, AudioEvent) -> Void)?
  var control: ((SystemControl) -> Void)?
  private var player = AudioPlayer.makePlayer()
  private let nowPlaying: NowPlayingManager
  #if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
  var hasSimulatorArtwork: Bool { nowPlaying.hasSimulatorArtwork }
  #endif
  private var currentId: ReaderID?
  private var localFile = false
  private var upcoming: (ReaderID, AVPlayerItem)?
  private var observer: Any?
  private var itemObservation: NSKeyValueObservation?
  private var stateObservation: NSKeyValueObservation?
  private var playerObservation: NSKeyValueObservation?
  private var itemNotifications: [NSObjectProtocol] = []
  private var audioNotifications: [NSObjectProtocol] = []
  private var activation: Task<Void, Never>?
  private var preparing = false
  // A ready item must schedule its initial seek just once. This stays
  // true after success. Only preparing gates the media clock and meter.
  private var positionRequested = false
  private var wantsPlayback = false
  private var sessionActive = false
  private var mixing = false
  private var preset = SoundPreset.original
  private var fastPace = false
  private var metering = false
  private var boosted = false
  private var effects: ItemEffects?
  private var nextEffects: ItemEffects?
  private var reported: ProcessingState?
  private var startMs: Int64 = 0
  private var rate: Float = 1

  var mediaMs: Int64? {
    guard currentId != nil, !preparing else { return nil }
    let seconds = player.currentTime().seconds
    guard seconds.isFinite, seconds >= 0, seconds < 9_007_199_254_740 else { return nil }
    return Int64((seconds * 1000).rounded())
  }

  init(covers: CoverStore) {
    nowPlaying = NowPlayingManager(covers: covers)
    nowPlaying.command = { [weak self] in self?.control?($0) }
  }

  private static func makePlayer() -> AVQueuePlayer {
    let player = AVQueuePlayer()
    player.allowsExternalPlayback = false
    player.actionAtItemEnd = .pause
    player.automaticallyWaitsToMinimizeStalling = true
    return player
  }

  private func asset(_ source: AudioSource) throws -> AVURLAsset {
    switch source {
    case .file(let url):
      guard url.isFileURL else { throw ReaderError.unavailable }
      return AVURLAsset(url: url)
    case .stream(let access):
      let secure = access.url.scheme == "https"
      guard secure || (access.local?.valid == true && access.local?.origin.owns(access.url) == true),
        access.url.path.hasPrefix(access.path),
        Credentials.valid(access.cookieValue), access.expiresAt > Date()
      else { throw ReaderError.invalidSession }
      // Omit Domain to get a host-only cookie. The master's version directory
      // also contains the authenticated init and media segments.
      let lifetime = max(1, Int(access.expiresAt.timeIntervalSinceNow))
      let name = secure ? Credentials.accessName : "audiobook-access"
      let security = secure ? "; Secure" : ""
      let field = "\(name)=\(access.cookieValue); Path=\(access.path); Max-Age=\(lifetime)\(security); HttpOnly"
      let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": field], for: access.url)
      guard cookies.count == 1, cookies[0].isSecure == secure, cookies[0].path == access.path else {
        throw ReaderError.invalidSession
      }
      return AVURLAsset(
        url: access.url,
        options: [AVURLAssetHTTPCookiesKey: cookies, AVURLAssetAllowsCellularAccessKey: secure]
      )
    }
  }

  private func rebuildPlayer() {
    // AVPlayer's failed status is terminal. A fresh item alone cannot
    // revive it. Keep the active timer's gain when replacing the engine.
    let volume = player.volume
    player = Self.makePlayer()
    player.volume = volume
  }

  func load(_ source: AudioSource, at ms: Int64, id: ReaderID) throws {
    clear()
    if player.status == .failed { rebuildPlayer() }
    let item = AVPlayerItem(asset: try asset(source))
    if case .file = source { localFile = true }
    item.audioTimePitchAlgorithm = .timeDomain
    currentId = id
    effects = ItemEffects(item: item, source: source)
    setEffects(preset, fast: fastPace)
    preparing = true
    startMs = ms
    observeSystemEvents()
    observeItem(item, id: id)
    player.insert(item, after: nil)
  }

  func seekInItem(to ms: Int64, id: ReaderID) -> Bool {
    guard player.status != .failed, let item = player.currentItem, item.status == .readyToPlay, ms >= 0,
      currentId != nil, upcoming == nil
    else { return false }
    if !localFile {
      let destination = CMTime(value: ms, timescale: 1_000)
      guard item.seekableTimeRanges.contains(where: { $0.timeRangeValue.containsTime(destination) }) else {
        return false
      }
    }
    currentId = nil
    effects?.reset()
    halt()
    detachItem()
    item.cancelPendingSeeks()
    currentId = id
    preparing = true
    positionRequested = true
    observeItem(item, id: id)
    positionItem(at: ms, id: id)
    return true
  }

  func limitPlayback(to ms: Int64?) {
    guard let item = player.currentItem else { return }
    // A redundant end-time change while repositioning can interrupt the
    // seek. In particular every intermediate repeat has the same cutoff.
    let end = ms.map { CMTime(value: $0, timescale: 1_000) } ?? .invalid
    let previous = item.forwardPlaybackEndTime
    guard previous.isValid != end.isValid || (end.isValid && CMTimeCompare(previous, end) != 0) else { return }
    item.forwardPlaybackEndTime = end
  }

  func fullyBuffered(through endMs: Int64) -> Bool {
    guard endMs > 0, let item = player.currentItem, item.status == .readyToPlay,
      !item.isPlaybackBufferEmpty, item.isPlaybackLikelyToKeepUp, !preparing,
      item.duration.isNumeric, let clock = mediaMs
    else { return false }
    let duration = item.duration.seconds
    let expected = Double(endMs) / 1000
    guard duration.isFinite && duration > 0, abs(duration - expected) < 0.45 else { return false }
    // Independent ranges may have holes. The range containing our current
    // position must also reach the end of a finite, finalized item.
    return item.loadedTimeRanges.contains { sample in
      let range = sample.timeRangeValue
      return range.start.seconds <= Double(clock) / 1000 && range.end.seconds >= duration
    }
  }

  func stage(_ source: AudioSource, id: ReaderID) -> Bool {
    guard upcoming == nil, let current = player.currentItem, let asset = try? asset(source) else { return false }
    let item = AVPlayerItem(asset: asset)
    item.audioTimePitchAlgorithm = .timeDomain
    guard player.canInsert(item, after: current) else { return false }
    nextEffects = ItemEffects(item: item, source: source)
    nextEffects?.configure(preset, fast: fastPace, meter: metering)
    player.insert(item, after: current)
    upcoming = (id, item)
    return true
  }

  func discardUpcoming() {
    guard let (_, item) = upcoming else { return }
    upcoming = nil
    nextEffects?.cancel()
    nextEffects = nil
    player.remove(item)
  }

  func advance(to id: ReaderID) -> Bool {
    guard player.status != .failed, let (next, item) = upcoming, next == id, item.status != .failed else {
      return false
    }
    detachItem()
    upcoming = nil
    if player.currentItem !== item { player.advanceToNextItem() }
    guard player.currentItem === item else { return false }
    currentId = id
    effects?.cancel()
    effects = nextEffects
    localFile = (item.asset as? AVURLAsset)?.url.isFileURL == true
    nextEffects = nil
    boosted = false
    reported = nil
    startMs = 0
    preparing = true
    positionRequested = false
    observeItem(item, id: id)
    return true
  }

  func setMetering(_ enabled: Bool) {
    guard enabled != metering else { return }
    metering = enabled
    effects?.configure(preset, fast: fastPace, meter: enabled)
    nextEffects?.configure(preset, fast: fastPace, meter: enabled)
  }

  var audioLevel: Float? {
    guard metering, wantsPlayback, !preparing,
      player.timeControlStatus == .playing, let time = mediaMs, let rms = effects?.level(at: time)
    else { return nil }
    return rms * player.volume
  }

  func setEffects(_ value: SoundPreset, fast: Bool) {
    preset = value
    fastPace = fast
    effects?.configure(value, fast: fast, meter: metering)
    nextEffects?.configure(value, fast: fast, meter: metering)
    reportProcessing()
    if !fast && boosted {
      boosted = false
      if wantsPlayback && player.rate > 0 { player.rate = rate }
    }
  }

  private func reportProcessing() {
    guard let currentId, let status = effects?.state, reported != status else { return }
    reported = status
    event?(currentId, .processing(status))
  }

  private func pace(at time: Int64) {
    guard wantsPlayback, !preparing, player.timeControlStatus == .playing,
      player.rate > 0, let item = player.currentItem
    else { return }
    let quiet = fastPace && item.canPlayFastForward && effects?.quiet(at: time) == true
    guard quiet != boosted else { return }
    boosted = quiet
    // Rate changes preserve AVPlayer's media clock. Never seek past speech.
    player.rate = quiet ? min(3.5, max(2, rate * 1.8)) : rate
  }

  func setGain(_ gain: Float) { player.volume = max(0, min(1, gain)) }

  func mixWithOthers(_ enabled: Bool) {
    guard mixing != enabled else { return }
    mixing = enabled
    activation?.cancel()
    let active = sessionActive
    sessionActive = false
    if currentId != nil, wantsPlayback {
      do { try play(rate: Double(rate)) } catch { control?(.audioUnavailable) }
    } else if active {
      AudioSession.deactivate()
    }
  }

  func play(rate: Double) throws {
    guard let id = currentId else { throw ReaderError.unavailable }
    wantsPlayback = true
    boosted = false
    self.rate = Float(rate)
    player.defaultRate = self.rate
    if sessionActive {
      startIfReady()
      return
    }
    activation?.cancel()
    activation = Task { [weak self, mixing] in
      guard !Task.isCancelled else { return }
      let active = await AudioSession.activate(mix: mixing)
      guard let self, !Task.isCancelled, id == currentId, wantsPlayback else { return }
      activation = nil
      if !active {
        control?(.audioUnavailable)
        return
      }
      sessionActive = true
      startIfReady()
    }
  }

  private func startIfReady() {
    guard wantsPlayback, !preparing, sessionActive, player.currentItem?.status == .readyToPlay else { return }
    player.play()
    player.rate = rate
  }

  func pause() {
    halt(releaseAudio: true)
  }

  // A user pause hands the audio session back to iOS (including for
  // offline files). An in-place seek or track change keeps a live session.
  private func halt(releaseAudio: Bool = false) {
    let activating = activation != nil
    activation?.cancel()
    activation = nil
    wantsPlayback = false
    player.pause()
    if activating || (releaseAudio && sessionActive) {
      sessionActive = false
      AudioSession.deactivate()
    }
  }

  func clear() {
    currentId = nil
    effects?.cancel()
    nextEffects?.cancel()
    effects = nil
    nextEffects = nil
    boosted = false
    reported = nil
    localFile = false
    halt()
    preparing = false
    positionRequested = false
    upcoming = nil
    detachItem()
    player.currentItem?.cancelPendingSeeks()
    player.removeAllItems()
  }

  private func detachItem() {
    stateObservation = nil
    playerObservation = nil
    itemObservation = nil
    for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
    itemNotifications.removeAll()
    if let observer { player.removeTimeObserver(observer) }
    observer = nil
  }

  func stop() {
    clear()
    nowPlaying.clear()
    for token in audioNotifications { NotificationCenter.default.removeObserver(token) }
    audioNotifications.removeAll()
    sessionActive = false
    AudioSession.deactivate()
  }

  func update(_ info: PlayingInfo?) {
    if let info { nowPlaying.update(info) } else { nowPlaying.clear() }
  }
}

private extension AudioPlayer {
  func observeItem(_ item: AVPlayerItem, id: ReaderID) {
    itemObservation = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] _, _ in
      Task { @MainActor [weak self] in self?.checkItem(id) }
    }
    playerObservation = player.observe(\.status, options: [.new]) { @Sendable [weak self] _, _ in
      Task { @MainActor [weak self] in
        guard let self, currentId == id, player.status == .failed else { return }
        event?(id, .failed(Self.failure(player.error as NSError?)))
      }
    }
    stateObservation = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] _, _ in
      Task { @MainActor [weak self] in self?.checkState(id) }
    }
    let center = NotificationCenter.default
    itemNotifications = [
      center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) {
        [weak self] _ in
        Task { @MainActor [weak self] in self?.event?(id, .ended) }
      },
      center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) {
        [weak self] note in
        let issue = Self.failure(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)
        Task { @MainActor [weak self] in self?.event?(id, .failed(issue)) }
      },
      center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) {
        [weak self] _ in
        Task { @MainActor [weak self] in self?.event?(id, .buffering) }
      },
    ]
    observer = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 8),
      queue: .main
    ) { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, currentId == id, let time = mediaMs else { return }
        reportProcessing()
        pace(at: time)
        event?(id, .time(time))
      }
    }
  }

  func checkItem(_ id: ReaderID) {
    guard currentId == id, let item = player.currentItem else { return }
    if item.status == .failed {
      let status = item.errorLog()?.events.last?.errorStatusCode
      let issue: AudioFailure = status == 401 ? .credentials : Self.failure(item.error as NSError?)
      event?(id, .failed(issue))
    } else if item.status == .readyToPlay, preparing, !positionRequested {
      reportProcessing()
      positionRequested = true
      guard startMs > 0 else {
        preparing = false
        startIfReady()
        checkState(id)
        return
      }
      positionItem(at: startMs, id: id)
    }
  }

  func positionItem(at ms: Int64, id: ReaderID) {
    let time = CMTime(value: ms, timescale: 1000)
    player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { @Sendable [weak self] done in
      Task { @MainActor [weak self] in
        guard let self, currentId == id else { return }
        preparing = false
        guard done else { event?(id, .failed(.transport)); return }
        startIfReady()
        checkState(id)
      }
    }
  }

  func checkState(_ id: ReaderID) {
    guard currentId == id, wantsPlayback, !preparing else { return }
    switch player.timeControlStatus {
    case .playing: event?(id, .playing)
    case .waitingToPlayAtSpecifiedRate: event?(id, .buffering)
    default: break
    }
  }

  nonisolated static func failure(_ error: NSError?) -> AudioFailure {
    guard let error else { return .transport }
    if error.domain == AVFoundationErrorDomain {
      switch error.code {
      case AVError.Code.decodeFailed.rawValue, AVError.Code.decoderNotFound.rawValue,
        AVError.Code.fileFormatNotRecognized.rawValue, AVError.Code.fileFailedToParse.rawValue:
        return .decoding
      default: break
      }
    }
    if error.domain == NSURLErrorDomain, error.code == NSURLErrorUserAuthenticationRequired { return .credentials }
    return .transport
  }

  func observeSystemEvents() {
    guard audioNotifications.isEmpty else { return }
    let center = NotificationCenter.default
    audioNotifications = [
      center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) {
        [weak self] note in
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return }
        let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        Task { @MainActor [weak self] in
          if type == .began {
            self?.sessionActive = false
            self?.control?(.interrupt)
          } else {
            self?.control?(.interruptionEnded(resume: resume))
          }
        }
      },
      center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) {
        [weak self] note in
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
          AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
        else { return }
        Task { @MainActor [weak self] in self?.control?(.unplug) }
      },
      center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) {
        [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          clear()
          rebuildPlayer()
          sessionActive = false
          AudioSession.reset(mix: mixing)
          control?(.mediaServicesReset)
        }
      },
    ]
  }
}
