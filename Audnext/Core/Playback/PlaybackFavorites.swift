import Foundation
import Observation

/// Even a command buffered by iOS must address the exact playback that
/// advertised it. A later visit to the same file gets a new binding.
struct FavoriteTarget: Sendable, Equatable {
  let item: ReaderID
  let version: ReaderID
  let track: ReaderID
  let binding: ReaderID
}

@MainActor @Observable
final class PlaybackFavorites {
  let api: ReaderAPI
  private(set) var target: FavoriteTarget?
  private(set) var active: Bool?
  private(set) var writing = false
  private(set) var requested: Bool?
  @ObservationIgnored private var snapshot: Set<ReaderID>?
  @ObservationIgnored private var loading: Task<Void, Never>?
  @ObservationIgnored private var timeout: Task<Void, Never>?
  @ObservationIgnored private var writer: Task<Void, Never>?
  @ObservationIgnored var changed: (@MainActor (String?) -> Void)?
  @ObservationIgnored var saved: (@MainActor () -> Void)?
  @ObservationIgnored var wait: Duration = .seconds(5)
  @ObservationIgnored private var deadline: ContinuousClock.Instant?
  @ObservationIgnored var sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void = { limit in
    try await Task.sleep(until: limit, clock: .continuous)
  }

  init(api: ReaderAPI) { self.api = api }

  func select(item: ReaderID, version: ReaderID, track: ReaderID, verified: FavoriteTracks? = nil) {
    if let old = target, old.item == item && old.version == version && old.track == track { return }
    let reuse = target?.item == item && target?.version == version && !writing
    reset(keepSnapshot: reuse)
    let address = FavoriteTarget(item: item, version: version, track: track, binding: ReaderID())
    target = address
    if let verified, verified.mediaVersionId == version { snapshot = Set(verified.trackIds) }
    if let snapshot { active = snapshot.contains(track) } else { fetch(address) }
  }

  func reset(keepSnapshot: Bool = false) {
    loading?.cancel()
    writer?.cancel()
    timeout?.cancel()
    loading = nil
    timeout = nil
    deadline = nil
    writer = nil
    if !keepSnapshot { snapshot = nil }
    active = nil
    requested = nil
    writing = false
    target = nil
  }

  private func fetch(_ address: FavoriteTarget) {
    guard loading == nil else { return }
    loading = Task { [weak self, api] in
      do {
        let state = try await api.favoriteTracks(item: address.item)
        guard let self, !Task.isCancelled, target == address else { return }
        // After suspension the response may reach the main actor before a
        // timer whose deadline already passed. Do not replay an old tap.
        if let deadline, deadline <= .now {
          expire(address)
          return
        }
        guard state.mediaVersionId == address.version else { throw ReaderError.mediaChanged }
        snapshot = Set(state.trackIds)
        active = snapshot?.contains(address.track)
        loading = nil
        changed?(nil)
        apply(address)
      } catch {
        guard let self, !Task.isCancelled, target == address else { return }
        loading = nil
        timeout?.cancel()
        timeout = nil
        deadline = nil
        if requested != nil {
          requested = nil
          changed?(ReaderError.message(error))
        }
      }
    }
  }

  private func expire(_ address: FavoriteTarget) {
    guard target == address, active == nil, requested != nil else { return }
    requested = nil
    deadline = nil
    timeout?.cancel()
    timeout = nil
    loading?.cancel()
    loading = nil
    changed?("还未取得收藏状态，请稍后重试。")
  }

  func set(_ favorite: Bool, for address: FavoriteTarget) {
    guard address == target else { return }
    if writing && favorite == active { requested = nil; return }
    requested = favorite
    if active == nil {
      fetch(address)
      guard timeout == nil else { return }
      let limit = ContinuousClock.now.advanced(by: wait)
      deadline = limit
      timeout = Task { [weak self, sleepUntil] in
        do { try await sleepUntil(limit) } catch { return }
        guard let self, !Task.isCancelled, deadline == limit else { return }
        expire(address)
      }
    } else {
      apply(address)
    }
  }

  private func apply(_ address: FavoriteTarget) {
    guard !writing, address == target, let desired = requested, let previous = active else { return }
    timeout?.cancel()
    timeout = nil
    deadline = nil
    requested = nil
    guard desired != previous else { return }
    active = desired
    writing = true
    changed?(nil)
    writer = Task { [weak self, api] in
      guard !Task.isCancelled, self?.target == address else { return }
      let feedback: String
      do {
        try await api.setTrackFavorite(desired, item: address.item, track: address.track)
        guard let self, !Task.isCancelled, target == address else { return }
        if desired { snapshot?.insert(address.track) } else { snapshot?.remove(address.track) }
        saved?()
        feedback = desired ? "已收藏本集。" : "已取消本集收藏。"
      } catch {
        guard let self, !Task.isCancelled, target == address else { return }
        active = previous
        feedback = ReaderError.message(error)
      }
      guard let self, target == address else { return }
      writing = false
      writer = nil
      changed?(feedback)
      apply(address)
    }
  }

  func received(_ value: Bool, item: ReaderID, track: ReaderID) {
    guard let address = target, address.item == item, !writing else { return }
    if value { snapshot?.insert(track) } else { snapshot?.remove(track) }
    if address.track == track, active != nil { active = value; changed?(nil) }
    if loading != nil {
      loading?.cancel()
      loading = nil
      fetch(address)
    }
  }
}
