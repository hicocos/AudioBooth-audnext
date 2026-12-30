import Foundation

enum FavoriteStep: Sendable, Equatable {
  case next(ended: Bool, skippingInvalid: Bool)
  case previous
  case select(CollectionMember, start: Bool, point: Position?, chapter: Bool)

  var skippingInvalid: Bool {
    if case .next(_, let skipping) = self { return skipping }
    return false
  }

  var ended: Bool {
    if case .next(let ended, _) = self { return ended }
    return false
  }
}

extension ReaderPlayer {
  /// The initial selection is visible immediately. The server still decides
  /// whether this entry is a favorite and whether its audio can be played.
  func verifyInitialFavorite(_ entry: PlayRequest, source: FavoriteSource) async throws -> Bool {
    guard let check = source.initial else { return true }
    let anchor = queueAnchor
    let resolved = try await api.resolveFavorites(
      [entry] + (check == .picked ? [] : queue),
      source: source,
      exact: check == .picked
    )
    try Task.checkCancellation()
    guard let first = resolved.entries.first else { throw FavoriteStart.empty }
    if anchor != queueAnchor {
      // Edits to the upcoming queue are allowed while the current entry
      // is checked. They may not be replaced by a late page result.
      guard first.id == entry.id else { throw FavoriteStart.missing }
      return true
    }
    if first.id == entry.id {
      favoriteSource = resolved.source
      return true
    }
    // The read can outlive a pause, route disconnect or phone call.
    // Transfer the user's intent along with the verified replacement.
    let requested = wantsPlayback
    let resumeAfterCall = interruptionResume
    play(
      first,
      then: Array(resolved.entries.dropFirst()),
      precededBy: preceding,
      favorites: resolved.source
    )
    if !requested {
      pause()
      interruptionResume = resumeAfterCall
    }
    return false
  }

  func cancelFavoriteCheck(clearError: Bool = true) {
    favoriteRequest = ReaderID()
    favoriteJob?.cancel()
    favoriteJob = nil
    checkingFavorites = false
    if clearError {
      favoriteIssue = nil
      favoriteRetry = nil
    }
  }

  func retryFavorites() {
    guard let step = favoriteRetry, !checkingFavorites else { return }
    if step.ended && !wantsPlayback {
      resume()
    } else {
      followFavorites(step)
    }
  }

  /// A manual next tap does not stop the current output until the destination
  /// is known. At an actual media boundary, freeze the clock while checking.
  func followFavorites(_ step: FavoriteStep) {
    guard let source = favoriteSource, let current, let anchor = queueAnchor else { return }
    let candidates: [PlayRequest]
    var exact = false
    switch step {
    case .next:
      candidates = queue
    case .previous:
      candidates = Array(preceding.reversed())
    case .select(let id, _, _, _):
      guard let selected = queue.first(where: { $0.id == id }) ?? preceding.first(where: { $0.id == id }) else {
        return
      }
      candidates = [selected]
      exact = true
    }
    if checkingFavorites && favoriteRetry == step { return }
    cancelFavoriteCheck()
    if step.ended {
      resumeAtChapter = true
      clearOutput()
      state = wantsPlayback ? .loading : .paused
      publish()
    }
    let token = favoriteRequest
    checkingFavorites = true
    favoriteRetry = step
    favoriteJob = Task { [weak self, api] in
      do {
        let result = try await api.resolveFavorites(
          candidates,
          source: source,
          forward: step != .previous,
          exact: exact
        )
        guard let self, !Task.isCancelled, favoriteRequest == token, queueAnchor == anchor else { return }
        favoriteJob = nil
        checkingFavorites = false
        favoriteRetry = nil
        commitFavorite(result, step: step, from: current)
      } catch {
        guard let self, !Task.isCancelled, favoriteRequest == token, queueAnchor == anchor else { return }
        favoriteJob = nil
        checkingFavorites = false
        if step.skippingInvalid && !hasSession {
          notice = nil
          fail(ReaderError.explanation(ReaderError.message(error)))
          return
        }
        if step.ended { pause() }
        favoriteRetry = step
        favoriteIssue = ReaderError.message(error)
        if (error as? ReaderError) == FavoriteStart.missing { favoriteRetry = nil }
        publish()
      }
    }
  }

  private func commitFavorite(_ result: FavoriteResult, step: FavoriteStep, from current: PlayRequest) {
    favoriteSource = result.source
    guard let next = result.entries.first else {
      if step.skippingInvalid && !hasSession {
        notice = nil
        queue = []
        fail(FavoriteStart.empty)
        return
      } else if step == .previous {
        preceding = []
        sequenceID = ReaderID()
        saveQueue()
        notice = "前面没有仍可收听的收藏音频。"
      } else if step.ended {
        if case .episodes = sleep {
          queue = []
          endSleep()
        } else {
          finishBedtime()
          stop()
        }
      } else {
        sequenceID = ReaderID()
        queue = []
        clampQueueTimer()
        notice = "已经是最后一集收藏音频。"
      }
      publish()
      return
    }
    // The final page supplies the actual limit, including for manual
    // next and exact jumps that did not consume a full episode.
    defer { clampQueueTimer() }
    switch step {
    case .next(let ended, let skippingInvalid):
      if ended, case .episodes(let remaining) = sleep {
        guard remaining > 1 else {
          replaceFollowing(result.entries, after: current, precededBy: preceding, favorites: result.source)
          endSleep()
          return
        }
        sleep = .episodes(remaining - 1)
      }
      let history = skippingInvalid ? preceding : preceding + [current.inSequence]
      if skippingInvalid || result.entries.count != queue.count || result.entries.first?.id != queue.first?.id {
        sequenceID = ReaderID()
      }
      move(to: next, earlier: history, following: Array(result.entries.dropFirst()))
    case .previous:
      if result.entries.count != preceding.count { sequenceID = ReaderID() }
      move(to: next, earlier: Array(result.entries.dropFirst().reversed()), following: [current.inSequence] + queue)
    case .select(let id, let start, let point, let chapter):
      let all = preceding + [current.inSequence] + queue
      guard let index = all.firstIndex(where: { $0.id == id }) else { return }
      move(
        to: next,
        earlier: Array(all.prefix(index)),
        following: Array(all.dropFirst(index + 1)),
        requested: point,
        fromDirectory: chapter
      )
      if start && !wantsPlayback { resume() }
    }
  }
}
