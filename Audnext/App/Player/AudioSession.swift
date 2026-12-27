// Adapted from AudioBooth/Services/AudioSession.swift under MPL 2.0.
// This Source Code Form is subject to the terms of the Mozilla Public License,
// v. 2.0. If a copy of the MPL was not distributed with this file, You can
// obtain one at https://mozilla.org/MPL/2.0/.
import AVFAudio
import Foundation

enum AudioSession {
  private static let queue = DispatchQueue(label: "com.audnext.reader.audio", qos: .userInitiated)

  private static func configure(_ session: AVAudioSession, mix: Bool) throws {
    if mix {
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      return
    }
    do {
      try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
    } catch {
      // Some external routes cannot negotiate the long-form policy.
      try session.setCategory(.playback, mode: .spokenAudio, options: [])
    }
  }

  static func reset(mix: Bool) {
    queue.async { try? configure(AVAudioSession.sharedInstance(), mix: mix) }
  }

  static func activate(mix: Bool) async -> Bool {
    await withCheckedContinuation { continuation in
      queue.async {
        do {
          let session = AVAudioSession.sharedInstance()
          try configure(session, mix: mix)
          try session.setActive(true)
          continuation.resume(returning: true)
        } catch {
          continuation.resume(returning: false)
        }
      }
    }
  }

  static func deactivate() {
    queue.async {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }
}
