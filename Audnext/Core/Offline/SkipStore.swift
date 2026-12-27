import Foundation
import Observation

extension SkipSettings {
  var valid: Bool {
    !itemId.isEmpty && (0...9_007_199_254_740_991).contains(revision)
      && (0...180).contains(introSeconds) && (0...180).contains(outroSeconds)
  }
}

/// A pending edit is also the effective local rule. Even a reset to 0 / 0
/// must retain its revision and key until the server confirms the write.
@MainActor @Observable
final class SkipStore {
  private struct Entry: Codable, Equatable {
    let value: SkipSettings
    let key: ReaderID?
    var name: String { value.itemId.description + ".skip.json" }
  }

  enum Result: Equatable {
    case saved, pending, local, conflict
    var message: String {
      switch self {
      case .saved: "片头片尾已同步。"
      case .pending: "已在本机生效，联网后继续同步。"
      case .local: "站点暂不支持同步，设置仅在本机生效。"
      case .conflict: "其他设备已修改，已采用站点上的最新设置。"
      }
    }
  }

  let api: ReaderAPI
  private let files: DeviceFiles
  private var records: [ReaderID: Entry] = [:]
  private(set) var sending = Set<ReaderID>()
  private(set) var damaged = false
  private(set) var problem: String?
  @ObservationIgnored var changed: (@MainActor (SkipSettings, Result?) -> Void)?
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private var stopped = false
  var pending: Int { records.values.filter { $0.key != nil }.count }

  init(api: ReaderAPI, files: DeviceFiles) throws {
    self.api = api
    self.files = files
    for name in try files.names(ending: ".skip.json") {
      do {
        guard let entry: Entry = try files.load(name), entry.name == name, entry.value.valid else {
          throw ReaderError.storage
        }
        records[entry.value.itemId] = entry
      } catch { damaged = true }
    }
  }

  private func store(_ value: SkipSettings, key: ReaderID? = nil, outcome: Result? = nil) throws {
    guard !stopped, value.valid else { throw ReaderError.invalidResponse }
    let entry = Entry(value: value, key: key)
    try files.save(entry, as: entry.name)
    records[value.itemId] = entry
    changed?(value, outcome)
  }

  func local(_ item: ReaderID, fallback: SkipSettings? = nil) -> SkipSettings {
    let record = records[item]
    if let fallback, fallback.itemId == item && fallback.valid && record?.key == nil,
      fallback.revision > (record?.value.revision ?? -1)
    {
      return fallback
    }
    return record?.value ?? SkipSettings(itemId: item, revision: 0, introSeconds: 0, outroSeconds: 0)
  }

  func read(_ item: ReaderID, online: Bool, fallback: SkipSettings? = nil) async -> SkipSettings {
    let before = records[item]
    let local = self.local(item, fallback: fallback)
    guard !stopped, online && before?.key == nil else { return local }
    do {
      let value = try await api.skipSettings(item: item)
      guard !Task.isCancelled, !stopped, before == records[item], value.revision >= local.revision else {
        return self.local(item, fallback: fallback)
      }
      if before?.value != value { try store(value) }
      return value
    } catch { return self.local(item, fallback: fallback) }
  }

  func save(_ original: SkipSettings, intro: Int, outro: Int, online: Bool) async throws -> Result {
    guard !sending.contains(original.itemId) else { throw ReaderError.explanation("正在同步这本书，请稍后再保存。") }
    let value = SkipSettings(
      itemId: original.itemId,
      revision: original.revision,
      introSeconds: intro,
      outroSeconds: outro
    )
    guard original.valid && value.valid else { throw ReaderError.explanation("片头和片尾各可设置 0 至 180 秒。") }
    if let current = records[original.itemId], current.value != original,
      current.key != nil || current.value.revision >= original.revision
    {
      return .conflict
    }
    try store(value, key: ReaderID())
    guard online else { return .pending }
    return await upload(original.itemId)
  }

  @discardableResult
  func upload(_ item: ReaderID) async -> Result {
    guard !stopped, let entry = records[item], let key = entry.key, sending.insert(item).inserted else {
      return .pending
    }
    defer { sending.remove(item) }
    let draft = entry.value
    do {
      let confirmed: SkipSettings
      let result: Result
      do {
        confirmed = try await api.saveSkipSettings(
          draft,
          intro: draft.introSeconds,
          outro: draft.outroSeconds,
          key: key
        )
        result = .saved
      } catch let error as ReaderError where error.code == "REVISION_MISMATCH" {
        let server = try await api.skipSettings(item: item)
        guard server.revision > draft.revision else { throw ReaderError.invalidResponse }
        confirmed = server
        result = .conflict
      } catch ReaderError.server(404, _, _), ReaderError.server(405, _, _), ReaderError.server(501, _, _) {
        confirmed = draft
        result = .local
      }
      guard !stopped && records[item] == entry else { return .pending }
      try store(confirmed, outcome: result)
      problem = nil
      return result
    } catch {
      if !Task.isCancelled && !stopped { problem = ReaderError.message(error) }
      return .pending
    }
  }

  func retry() {
    guard !stopped && worker == nil && pending > 0 else { return }
    worker = Task { [weak self] in
      guard let self else { return }
      defer { worker = nil }
      for (id, entry) in records where entry.key != nil {
        guard !stopped, !Task.isCancelled else { return }
        await upload(id)
      }
    }
  }

  func close() {
    stopped = true
    worker?.cancel()
    changed = nil
  }
}
