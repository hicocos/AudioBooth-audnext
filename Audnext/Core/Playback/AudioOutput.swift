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
  case ended
  case failed(AudioFailure)
}

enum SystemControl: Sendable {
  case play, pause, toggle, stop, previous, next, bookmark
  case move(Int64)
  case seek(Int64)
  case rate(Double)
  case interrupt
  case interruptionEnded(resume: Bool)
  case unplug
  case audioUnavailable
  case mediaServicesReset
}

struct PlayingInfo: Sendable {
  let item: ReaderID
  let title: String
  let chapter: String?
  let author: String
  let durationMs: Int64
  let positionMs: Int64
  let speed: Double
  let seekStep: Int64
  let playing: Bool
  let cover: Cover?
}

/// Adapted from AudioBooth's AudioPlayer event boundary. The AVFoundation
/// adapter has no credentials store or knowledge of books, sessions or sync.
@MainActor
protocol AudioOutput: AnyObject {
  var event: ((ReaderID, AudioEvent) -> Void)? { get set }
  var control: ((SystemControl) -> Void)? { get set }
  var mediaMs: Int64? { get }

  func load(_ source: AudioSource, at ms: Int64, id: ReaderID) throws
  func seekInFile(to ms: Int64, id: ReaderID) -> Bool
  func stage(_ source: AudioSource, id: ReaderID) -> Bool
  func advance(to id: ReaderID) -> Bool
  func play(rate: Double) throws
  func pause()
  func clear()
  func stop()
  func update(_ info: PlayingInfo?)
}

extension AudioOutput {
  func seekInFile(to ms: Int64, id: ReaderID) -> Bool { false }
  func stage(_ source: AudioSource, id: ReaderID) -> Bool { false }
  func advance(to id: ReaderID) -> Bool { false }
}

struct PlayRequest: Codable, Sendable, Equatable, Identifiable {
  let itemId: ReaderID
  let title: String
  let selection: TrackSelection?
  let position: Position?
  let download: ReaderID?
  var id: CollectionMember { CollectionMember(itemId, track: selection?.track.id) }

  init(
    _ item: ReaderID,
    title: String,
    selection: TrackSelection? = nil,
    position: Position? = nil,
    download: ReaderID? = nil
  ) {
    itemId = item
    self.title = title
    self.selection = selection
    self.position = position
    self.download = download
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
    Self(itemId, title: title, selection: selection, position: position, download: version)
  }

  func resuming(_ position: Position) -> Self {
    Self(itemId, title: title, selection: selection, position: position, download: download)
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
