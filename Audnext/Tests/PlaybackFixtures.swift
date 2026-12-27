import Foundation
import Testing

@testable import AudnextCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Edition: Sendable {
  let version = ReaderID()
  let first = ReaderID()
  let second = ReaderID()
  let item = ReaderID()
  let session = ReaderID()
  let branch = ReaderID()
  let target = ReaderID()
  let job = ReaderID()

  var layout: String {
    """
    {"media_version_id":"\(version)","duration_ms":150000,"chapters":[],"tracks":[
    {"track_id":"\(first)","ordinal":1,"offset_ms":0,"duration_ms":60000,"label":"上集"},
    {"track_id":"\(second)","ordinal":2,"offset_ms":60000,"duration_ms":90000,"label":"下集"}]}
    """
  }

  var detail: Data {
    Data(
      """
      {"item_id":"\(item)","title":"海岸","availability":"available","media_version_id":"\(version)",
      "duration_ms":150000,"authors":[],"narrators":[],"series":[],"tags":[],"favorite":false,
      "permissions":{"play":true,"download":false},"timeline":\(layout)}
      """.utf8
    )
  }

  func point(_ ms: Int64) -> String {
    let track = ms < 60000 ? first : second
    return """
      {"media_version_id":"\(version)","track_id":"\(track)","book_ms":\(ms),"track_ms":\(ms < 60000 ? ms : ms - 60000)}
      """
  }

  func lease(_ state: String = "active", start: Int64 = 0) -> String {
    """
    {"session_id":"\(session)","branch_id":"\(branch)","device_id":"\(Fixture.device)",
    "item_id":"\(item)","media_version_id":"\(version)","branch_mode":"progress","track_selection":true,
    "state":"\(state)","initial_base_revision":7,"start_position":\(point(start)),
    "active_until":"2099-01-01T02:00:00Z","sync_deadline_at":"2099-01-31T00:00:00Z"}
    """
  }

  func playback(at ms: Int64 = 0, mode: String = "direct", start: Int64 = 0, preparing: Bool = false) -> Data {
    func media(_ kind: String, _ id: ReaderID, _ track: ReaderID?, _ origin: Int) -> String {
      let trackValue = track.map { "\"\($0)\"" } ?? "null"
      let window = kind == "manifests" ? ",\"window_end_ms\":130000" : ""
      return """
        {"kind":"\(kind)","resource_id":"\(id)","track_id":\(trackValue),
        "url":"/api/v1/media/\(version)/\(kind)/\(id)","time_origin_ms":\(origin)\(window)}
        """
    }
    let resources: String
    switch mode {
    case "direct": resources = media("tracks", second, second, 60000) + "," + media("tracks", first, first, 0)
    case "remux": resources = media("artifacts", ReaderID(), second, 60000)
    default: resources = media("manifests", job, nil, 70000)
    }
    let body =
      preparing ? #""state":"preparing","retry_after_seconds":1"# : "\"state\":\"ready\",\"resources\":[\(resources)]"
    return Data(
      """
      {"session":\(lease(start: start)),"target_id":"\(target)","job_id":"\(job)","timeline":\(layout),
      "position":\(point(ms)),"mode":"\(mode)",\(body)}
      """.utf8
    )
  }

  func grant() throws -> PlaybackLease { try Wire.decode(from: Data(lease().utf8)) }

  static func receipt(_ body: Data, conflict: ReaderID? = nil, badHash: Bool = false) throws -> Response {
    let batch: Batch = try Wire.decode(from: body)
    let ids = batch.events.map { "\"\($0.eventId)\"" }.joined(separator: ",")
    let outcome: String
    if let conflict {
      outcome = "\"outcome\":\"conflict_pending\",\"next_base_revision\":null,\"conflict_id\":\"\(conflict)\""
    } else {
      outcome = "\"outcome\":\"applied\",\"next_base_revision\":\(batch.baseRevision + 1)"
    }
    return Response(
      200,
      data: Data(
        """
        {"durable":true,"request_sha256":"\(badHash ? "bad" : Wire.digest(body))","batch_id":"\(batch.batchId)",
        "branch_id":"\(batch.branchId)","event_ids":[\(ids)],"base_revision":\(batch.baseRevision),
        "accepted_through_sequence":\(batch.events.last!.sequence),\(outcome)}
        """.utf8
      )
    )
  }
}

func deviceFiles(_ api: ReaderAPI) throws -> DeviceFiles {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Audnext-\(ReaderID())")
  return try DeviceFiles(identity: api.identity, root: directory)
}

@MainActor
final class OutputStub: AudioOutput {
  var event: ((ReaderID, AudioEvent) -> Void)?
  var control: ((SystemControl) -> Void)?
  var mediaMs: Int64?
  var current: ReaderID?
  var info: PlayingInfo?
  var upcoming: ReaderID?
  var advances = 0
  var gain: Float = 1
  func setGain(_ value: Float) { gain = value }
  var limit: Int64?
  func limitPlayback(to ms: Int64?) { limit = ms }
  var loads = 0
  var seeks = 0
  var canSeek = true
  var bufferedThrough: Int64 = 0
  func fullyBuffered(through endMs: Int64) -> Bool { bufferedThrough >= endMs }

  func seekInItem(to ms: Int64, id: ReaderID) -> Bool {
    guard current != nil, canSeek else { return false }
    seeks += 1
    current = id
    mediaMs = ms
    return true
  }

  func stage(_ source: AudioSource, id: ReaderID) -> Bool {
    upcoming = id
    return true
  }
  func discardUpcoming() { upcoming = nil }
  func advance(to id: ReaderID) -> Bool {
    guard upcoming == id else { return false }
    current = id
    upcoming = nil
    mediaMs = 0
    advances += 1
    return true
  }

  func load(_ source: AudioSource, at ms: Int64, id: ReaderID) throws {
    loads += 1
    current = id
    mediaMs = ms
  }
  var startsImmediately = true
  var playRates: [Double] = []

  func play(rate: Double) throws {
    playRates.append(rate)
    if let current, startsImmediately { event?(current, .playing) }
  }
  var pauses = 0
  func pause() { pauses += 1 }
  func clear() { limit = nil; current = nil; mediaMs = nil; upcoming = nil }
  func stop() { clear() }
  func update(_ info: PlayingInfo?) { self.info = info }

  func tick(_ ms: Int64) {
    mediaMs = ms
    if let current { event?(current, .time(ms)) }
  }
}
