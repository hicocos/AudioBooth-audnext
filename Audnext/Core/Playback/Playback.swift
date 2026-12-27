import Foundation

struct PlaybackLease: Codable, Sendable, Equatable {
  enum State: String, Codable, Sendable { case active, suspended, closed }
  enum BranchMode: String, Codable, Sendable {
    case progress
    case historyOnly = "history_only"
  }
  let sessionId: ReaderID
  let branchId: ReaderID
  let branchMode: BranchMode
  let deviceId: ReaderID
  let itemId: ReaderID
  let mediaVersionId: ReaderID
  let initialBaseRevision: Int64
  let startPosition: Position
  let activeUntil: Date
  let syncDeadlineAt: Date
  let state: State
  let trackSelection: Bool?

  func matches(_ other: Self) -> Bool {
    sessionId == other.sessionId && branchId == other.branchId && deviceId == other.deviceId
      && itemId == other.itemId && mediaVersionId == other.mediaVersionId
      && initialBaseRevision == other.initialBaseRevision && startPosition == other.startPosition
  }

  var renewalDelay: TimeInterval {
    let remaining = activeUntil.timeIntervalSinceNow
    return max(1, remaining - min(45, max(1, remaining / 3)))
  }
}

struct MediaResource: Decodable, Sendable {
  enum Kind: String, Decodable, Sendable { case tracks, artifacts, manifests }
  let kind: Kind
  let resourceId: ReaderID
  let trackId: ReaderID?
  let url: String
  let timeOriginMs: Int64
  let windowEndMs: Int64?
  let lengthBytes: Int64?
  let contentType: String?

  func validatePath(version: ReaderID) throws {
    guard !resourceId.isEmpty, !version.isEmpty,
      url == "/api/v1/media/\(version)/\(kind.rawValue)/\(resourceId)",
      kind != .tracks || resourceId == trackId
    else { throw ReaderError.invalidResponse }
  }
}

/// A direct track, remuxed track or HLS window. Offsets in the media asset
/// and in the book deliberately have separate representations.
protocol AudioWindow: Sendable {
  var originMs: Int64 { get }
  var endMs: Int64 { get }
}

extension AudioWindow {
  func bookTime(_ mediaMs: Int64) -> Int64 { originMs + min(max(0, mediaMs), endMs - originMs) }
}

extension Track: AudioWindow {
  var originMs: Int64 { offsetMs }
  var endMs: Int64 { offsetMs + durationMs }
}

struct MediaSlice: AudioWindow {
  let resource: MediaResource
  let version: ReaderID
  let endMs: Int64

  var originMs: Int64 { resource.timeOriginMs }
  func includes(_ ms: Int64) -> Bool { originMs <= ms && ms < endMs }
  func assetTime(_ bookMs: Int64) -> Int64 { min(endMs, max(originMs, bookMs)) - originMs }
}

struct Playback: Decodable, Sendable {
  enum State: String, Decodable, Sendable { case ready, preparing }
  enum Mode: String, Decodable, Sendable { case direct, remux, transcode }

  let session: PlaybackLease
  let targetId: ReaderID
  let timeline: Timeline
  let position: Position
  let mode: Mode
  let state: State
  let resources: [MediaResource]?
  let retryAfterSeconds: Int?
  let jobId: ReaderID?

  func validate(device: ReaderID, item: ReaderID, version: ReaderID, expected: Position? = nil) throws {
    guard !targetId.isEmpty, !session.sessionId.isEmpty, !session.branchId.isEmpty,
      session.itemId == item, session.deviceId == device, session.mediaVersionId == version,
      timeline.mediaVersionId == version, timeline.contains(position), timeline.contains(session.startPosition),
      expected == nil || position == expected, session.initialBaseRevision >= 0
    else { throw ReaderError.invalidResponse }
    guard session.state != .closed else { throw ReaderError.server(409, "SESSION_CLOSED") }
    if state == .preparing {
      guard let retryAfterSeconds, (1...300).contains(retryAfterSeconds) else { throw ReaderError.invalidResponse }
    }
  }

  func slice(at ms: Int64) throws -> MediaSlice? {
    guard state == .ready, (0..<timeline.durationMs).contains(ms), let resources else { return nil }
    let track = timeline.track(at: ms)
    let resource: MediaResource?
    switch mode {
    case .direct: resource = resources.first { $0.kind == .tracks && $0.trackId == track.id }
    case .remux: resource = resources.first { $0.kind == .artifacts && $0.trackId == track.id }
    case .transcode:
      resource =
        resources.first { $0.kind == .manifests }
        ?? resources.first { $0.kind == .artifacts && $0.trackId == track.id }
    }
    guard let resource else { return nil }
    try resource.validatePath(version: timeline.mediaVersionId)
    let end: Int64
    if resource.kind == .manifests {
      guard let limit = resource.windowEndMs, resource.resourceId == jobId,
        (0...timeline.durationMs).contains(resource.timeOriginMs),
        resource.trackId == nil || resource.trackId == track.id,
        session.trackSelection != true
          || (position.trackId == track.id && resource.timeOriginMs >= track.offsetMs && limit <= track.endMs),
        limit <= timeline.durationMs, limit > resource.timeOriginMs
      else { throw ReaderError.invalidResponse }
      end = limit
    } else {
      guard resource.timeOriginMs == track.offsetMs else { throw ReaderError.invalidResponse }
      end = track.offsetMs + track.durationMs
    }
    let slice = MediaSlice(resource: resource, version: timeline.mediaVersionId, endMs: end)
    return slice.includes(ms) ? slice : nil
  }
}

enum PlaybackPreference: String, Codable, CaseIterable, Sendable {
  case automatic, hls, direct
  var label: String {
    switch self {
    case .automatic: "自动选择"
    case .hls: "优先转码"
    case .direct: "仅直放"
    }
  }
}

struct CreatePlayback: Encodable, Sendable {
  struct Format: Encodable, Sendable {
    let container: String
    let codec: String
  }
  struct Capabilities: Encodable, Sendable {
    let formats: [Format]
    let hls: Bool
  }

  let deviceId: ReaderID
  let itemId: ReaderID
  let mediaVersionId: ReaderID
  let startPosition: Position?
  let capabilities: Capabilities
  let preference: String

  init(device: ReaderID, item: ReaderID, timeline: Timeline, startMs: Int64?, mode: PlaybackPreference) {
    deviceId = device
    itemId = item
    mediaVersionId = timeline.mediaVersionId
    startPosition = startMs.map(timeline.position(at:))
    preference = mode == .direct ? "direct_only" : "auto"
    capabilities = Capabilities(
      formats: mode == .hls
        ? []
        : [
          Format(container: "mp3", codec: "mp3"),
          Format(container: "mp4", codec: "aac"),
          Format(container: "flac", codec: "flac"),
          Format(container: "wav", codec: "pcm_s16le"),
        ],
      hls: mode != .direct
    )
  }
}
