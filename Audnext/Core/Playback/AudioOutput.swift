import Foundation

enum AudioSource: Sendable {
  case stream(MediaAccess)
  case file(URL)
}

enum AudioFailure: Sendable { case transport, credentials, decoding }

enum AudioEvent: Sendable {
  case playing
  case buffering
  case time(Int64)
  case processing(ProcessingState)
  case ended
  case failed(AudioFailure)
}

/// MediaPlayer can dispatch an old callback after the user changes the
/// playlist, source or episode. Authorize it again at the point of use.
struct SystemBookmarkTarget: Sendable, Equatable {
  let scope: SeekScope
  let track: ReaderID
}

enum SystemControl: Sendable {
  case play, pause, toggle, stop, previous, next
  case favorite(Bool, FavoriteTarget)
  case bookmark(SystemBookmarkTarget)
  case move(Int64)
  case seek(Int64)
  case rate(Double)
  case interrupt
  case interruptionEnded(resume: Bool)
  case unplug
  case audioUnavailable
  case mediaServicesReset
}

struct PlayingInfo: Sendable, Equatable {
  let item: ReaderID
  let sequenceID: ReaderID
  let selection: CollectionMember
  let hasNext: Bool
  let title: String
  let chapter: String?
  let author: String
  let durationMs: Int64
  var positionMs: Int64
  let speed: Double
  let seekStep: Int64
  let backStep: Int64
  let playing: Bool
  let online: Bool
  let cover: Cover?
  let bookmarkTarget: SystemBookmarkTarget?
  let favoriteTarget: FavoriteTarget?
  let favorite: Bool
  let queueIndex: Int
  let queueCount: Int
}

/// iOS advances elapsed playback time from its last anchor and rate.
/// Republish immediately on a command, metadata change or clock drift.
/// Periodic anchors bound drift without pushing artwork every second.
struct NowPlayingClock {
  private var last: PlayingInfo?
  private var stamp: ContinuousClock.Instant = .now

  mutating func shouldUpdate(_ info: PlayingInfo, at now: ContinuousClock.Instant = .now) -> Bool {
    if var last {
      let previous = last.positionMs
      last.positionMs = info.positionMs
      if last == info {
        if !info.playing && previous == info.positionMs { return false }
        let elapsed = stamp.duration(to: now).components
        let milliseconds = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        let estimate = Double(previous) + milliseconds * info.speed
        if info.playing, (0..<15_000).contains(milliseconds), abs(estimate - Double(info.positionMs)) < 500 {
          return false
        }
      }
    }
    last = info
    stamp = now
    return true
  }
}

/// Adapted from AudioBooth's AudioPlayer event boundary. The AVFoundation
/// adapter has no credentials store or knowledge of books, sessions or sync.
@MainActor
protocol AudioOutput: AnyObject {
  var event: ((ReaderID, AudioEvent) -> Void)? { get set }
  var control: ((SystemControl) -> Void)? { get set }
  var mediaMs: Int64? { get }
  var audioLevel: Float? { get }
  func setMetering(_ enabled: Bool)
  func fullyBuffered(through endMs: Int64) -> Bool

  func setGain(_ gain: Float)
  func mixWithOthers(_ enabled: Bool)
  func setEffects(_ preset: SoundPreset, fast: Bool)
  func load(_ source: AudioSource, at ms: Int64, id: ReaderID) throws
  func seekInItem(to ms: Int64, id: ReaderID) -> Bool
  func stage(_ source: AudioSource, id: ReaderID) -> Bool
  func discardUpcoming()
  func limitPlayback(to ms: Int64?)
  func advance(to id: ReaderID) -> Bool
  func play(rate: Double) throws
  func pause()
  func clear()
  func stop()
  func update(_ info: PlayingInfo?)
}

extension AudioOutput {
  var audioLevel: Float? { nil }
  func setMetering(_ enabled: Bool) {}
  func fullyBuffered(through endMs: Int64) -> Bool { false }
  func setGain(_ gain: Float) {}
  func mixWithOthers(_ enabled: Bool) {}
  func setEffects(_ preset: SoundPreset, fast: Bool) {}
  func seekInItem(to ms: Int64, id: ReaderID) -> Bool { false }
  func stage(_ source: AudioSource, id: ReaderID) -> Bool { false }
  func discardUpcoming() {}
  func limitPlayback(to ms: Int64?) {}
  func advance(to id: ReaderID) -> Bool { false }
}

struct PlayRequest: Codable, Sendable, Equatable, Identifiable {
  let itemId: ReaderID
  let title: String
  let selection: TrackSelection?
  let position: Position?
  let download: ReaderID?
  let stream: PlaybackPreference?
  /// Optional for queues saved before directory selection was distinguished
  /// from an exact bookmark, shared position or manual seek.
  private let directory: Bool?
  var startsChapter: Bool { directory == true || position == nil }
  var id: CollectionMember { CollectionMember(itemId, track: selection?.track.id) }

  init(
    _ item: ReaderID,
    title: String,
    selection: TrackSelection? = nil,
    position: Position? = nil,
    download: ReaderID? = nil,
    stream: PlaybackPreference? = nil,
    fromDirectory: Bool = false
  ) {
    itemId = item
    self.title = title
    self.selection = selection
    self.position = position
    self.download = download
    self.stream = download == nil ? stream : nil
    directory = fromDirectory ? true : nil
  }

  func start(in timeline: Timeline) throws -> Int64? {
    let track = try selection?.checked(in: timeline)
    if let position {
      guard timeline.contains(position), track == nil || position.trackId == track?.id else {
        throw ReaderError.server(409, "MEDIA_VERSION_CHANGED")
      }
      return position.bookMs
    }
    return track?.offsetMs
  }

  func onDevice(_ version: ReaderID) -> Self {
    Self(
      itemId,
      title: title,
      selection: selection,
      position: position,
      download: version,
      fromDirectory: directory == true
    )
  }

  func streaming(_ mode: PlaybackPreference) -> Self {
    Self(itemId, title: title, selection: selection, position: position, stream: mode, fromDirectory: directory == true)
  }

  func resuming(_ position: Position) -> Self {
    Self(itemId, title: title, selection: selection, position: position, download: download, stream: stream)
  }
}

enum PlayerState: Equatable, Sendable {
  case idle, loading, buffering, playing, paused
  case failed(String)
}

enum SleepPlan: Equatable, Sendable {
  case until(Date)
  case chapter(Int64)
  case episodes(Int)
}
