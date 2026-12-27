import SwiftUI

/// The source view supplies a snapshot when the reader taps the action.
/// This never starts playback or mutates the source collection.
struct QueueActions: View {
  @Environment(ReaderContext.self) private var reader
  let entries: @MainActor () -> [PlayRequest]
  var added: (@MainActor () -> Void)?

  var body: some View {
    if let anchor = reader.player.queueAnchor, reader.player.resumeChoice == nil, reader.rules.webPlayback {
      Button("下一项播放", systemImage: "text.line.first.and.arrowtriangle.forward") {
        insert(.next, at: anchor)
      }
      Button("添加到连播末尾", systemImage: "text.append") {
        insert(.end, at: anchor)
      }
    }
  }

  private func insert(_ placement: QueuePlacement, at anchor: QueueAnchor) {
    guard reader.active, reader.rules.webPlayback else { return }
    do {
      let requests = try entries().flatMap { try reader.downloads.queueEntries(for: $0) }
      let count = try reader.player.enqueue(requests, placement: placement, at: anchor)
      if count == 0 { reader.message = "本次连播已有这些内容。"; return }
      reader.message = placement == .next ? "已安排 \(count) 项接着播放。" : "已添加到连播末尾，共 \(count) 项。"
      added?()
    } catch { reader.message = ReaderError.message(error) }
  }
}
