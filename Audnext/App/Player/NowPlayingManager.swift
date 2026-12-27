// Adapted from AudioBooth/Services/NowPlayingManager.swift under MPL 2.0.
// This Source Code Form is subject to the terms of the Mozilla Public License,
// v. 2.0. If a copy of the MPL was not distributed with this file, You can
// obtain one at https://mozilla.org/MPL/2.0/.
@preconcurrency import MediaPlayer
@preconcurrency import UIKit

@MainActor
final class NowPlayingManager {
  var command: ((SystemControl) -> Void)?
  private let covers: CoverStore
  private var handlers: [(MPRemoteCommand, Any)] = []
  private var current: PlayingInfo?
  private var clock = NowPlayingClock()
  private var artwork: MPMediaItemArtwork?
  private var artworkTask: Task<Void, Never>?
  private var binding = ReaderID()
  private var likeHandler: Any?

  init(covers: CoverStore) { self.covers = covers }

  func clear() {
    guard current != nil || !handlers.isEmpty else { return }
    current = nil
    clock = NowPlayingClock()
    artworkTask?.cancel()
    artworkTask = nil
    artwork = nil
    unbindCommands()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
  }

  private func unbindCommands() {
    binding = ReaderID()
    for (command, handler) in handlers {
      command.removeTarget(handler)
      command.isEnabled = false
    }
    handlers.removeAll()
    bindFavorite(nil)
  }

  func update(_ info: PlayingInfo) {
    // A queued remote seek belongs to the old episode's clock. Rebind
    // controls on a scope change but leave the album image and download intact.
    let changed =
      current?.selection != info.selection || current?.sequenceID != info.sequenceID
      || current?.seekStep != info.seekStep
    if changed {
      unbindCommands()
      bindCommands(step: info.seekStep)
    }
    if changed || current?.hasNext != info.hasNext {
      MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = info.hasNext
    }
    if current?.item != info.item || current?.cover != info.cover {
      artworkTask?.cancel()
      artwork = nil
      if let cover = info.cover {
        artworkTask = Task { [weak self] in
          guard let self, let image = try? await covers.image(cover, size: 480),
            !Task.isCancelled, current?.item == info.item, current?.cover == cover
          else { return }
          // MediaPlayer may request this image on a non-main queue.
          artwork = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
          publish()
        }
      }
    }
    if changed || current?.favoriteTarget != info.favoriteTarget { bindFavorite(info.favoriteTarget) }
    if info.favoriteTarget != nil,
      changed || current?.favoriteTarget != info.favoriteTarget || current?.favorite != info.favorite
    {
      MPRemoteCommandCenter.shared().likeCommand.isActive = info.favorite
    }
    current = info
    if clock.shouldUpdate(info) { publish() }
  }

  private func publish() {
    guard let current else { return }
    var info: [String: Any] = [
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
      MPNowPlayingInfoPropertyPlaybackQueueIndex: current.queueIndex,
      MPNowPlayingInfoPropertyPlaybackQueueCount: current.queueCount,
      MPMediaItemPropertyMediaType: MPMediaType.audioBook.rawValue,
      MPMediaItemPropertyTitle: current.chapter ?? current.title,
      MPMediaItemPropertyAlbumTitle: current.title,
      MPMediaItemPropertyPlaybackDuration: Double(current.durationMs) / 1000,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(current.positionMs) / 1000,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: current.speed,
      MPNowPlayingInfoPropertyPlaybackRate: current.playing ? current.speed : 0.0,
    ]
    if !current.author.isEmpty { info[MPMediaItemPropertyArtist] = current.author }
    if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  private func bind(_ remote: MPRemoteCommand, _ action: SystemControl) {
    let token = binding
    remote.isEnabled = true
    let handler = remote.addTarget { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, binding == token else { return }
        command?(action)
      }
      return .success
    }
    handlers.append((remote, handler))
  }

  private func bindFavorite(_ address: FavoriteTarget?) {
    let like = MPRemoteCommandCenter.shared().likeCommand
    if let likeHandler { like.removeTarget(likeHandler) }
    likeHandler = nil
    like.isActive = false
    like.isEnabled = address != nil
    guard let address else { return }
    like.localizedTitle = "收藏本集"
    like.localizedShortTitle = "收藏"
    let token = binding
    likeHandler = like.addTarget { @Sendable [weak self] event in
      guard let feedback = event as? MPFeedbackCommandEvent else { return .commandFailed }
      let desired = !feedback.isNegative
      Task { @MainActor [weak self] in
        guard let self, binding == token, current?.favoriteTarget == address else { return }
        command?(.favorite(desired, address))
      }
      return .success
    }
  }

  private func bindCommands(step: Int64) {
    let center = MPRemoteCommandCenter.shared()
    bind(center.playCommand, .play)
    bind(center.pauseCommand, .pause)
    bind(center.stopCommand, .stop)
    center.bookmarkCommand.isEnabled = false
    bind(center.togglePlayPauseCommand, .toggle)
    bind(center.nextTrackCommand, .next)
    bind(center.previousTrackCommand, .previous)
    center.skipForwardCommand.preferredIntervals = [NSNumber(value: Double(step) / 1000)]
    center.skipBackwardCommand.preferredIntervals = [NSNumber(value: Double(step) / 1000)]
    bind(center.skipForwardCommand, .move(step))
    bind(center.skipBackwardCommand, .move(-step))
    let token = binding
    let speed = center.changePlaybackRateCommand
    speed.isEnabled = true
    speed.supportedPlaybackRates = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    let rateHandler = speed.addTarget { @Sendable [weak self] event in
      guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
      let rate = Double(event.playbackRate)
      guard (0.5...3).contains(rate) else { return .commandFailed }
      Task { @MainActor [weak self] in
        guard let self, binding == token else { return }
        command?(.rate(rate))
      }
      return .success
    }
    handlers.append((speed, rateHandler))
    let seek = center.changePlaybackPositionCommand
    seek.isEnabled = true
    let handler = seek.addTarget { @Sendable [weak self] event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      let time = event.positionTime
      guard time.isFinite, (0..<9_007_199_254_740).contains(time) else { return .commandFailed }
      Task { @MainActor [weak self] in
        guard let self, binding == token else { return }
        command?(.seek(Int64((time * 1000).rounded())))
      }
      return .success
    }
    handlers.append((seek, handler))
  }
}
