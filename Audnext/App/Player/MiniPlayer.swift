import SwiftUI

struct MiniPlayer: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.playerTint) private var tint

  var body: some View {
    let player = reader.player
    if player.current != nil {
      HStack(spacing: 4) {
        Button {
          reader.openPlayer(resumePaused: reader.settings.resumeOnOpen)
        } label: {
          HStack(spacing: 12) {
            BookArtwork(cover: player.displayedCover, title: player.displayedTitle, size: 120, radius: 9)
              .frame(width: 45, height: 45)
              .overlay { if player.state == .playing { SoundEdge(radius: 9, small: true) } }
            VStack(alignment: .leading, spacing: 3) {
              Text(player.displayedTitle).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
              HStack(spacing: 5) {
                if player.state == .playing { SoundWave(small: true) }
                Text(
                  player.preparingCard == nil
                    ? (player.chapter?.title ?? "打开播放器") : (player.wantsPlayback ? "正在准备音频" : "已暂停准备")
                ).font(.caption).foregroundStyle(Color.muted)
              }
            }.lineLimit(1)
            Spacer(minLength: 0)
          }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
          DragGesture(minimumDistance: 24).onEnded { value in
            if value.translation.height < -32 && abs(value.translation.width) < -value.translation.height {
              reader.openPlayer(resumePaused: false)
            }
          }
        )
        .highPriorityGesture(
          LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            reader.openPlayer(resumePaused: false)
          }
        )
        .accessibilityAction(named: "只打开播放器") { reader.openPlayer(resumePaused: false) }
        if player.resumeChoice != nil {
          Button("选择位置") {
            reader.playSequence += 1
            reader.tab = .player
          }.font(.subheadline.weight(.medium))
        } else if player.wantsPlayback && (player.state == .loading || player.state == .buffering) {
          Button {
            player.pause()
          } label: {
            ProgressView().frame(width: 44, height: 44)
          }
          .accessibilityLabel("暂停")
        } else {
          SymbolButton(player.wantsPlayback ? "暂停" : "播放", player.wantsPlayback ? "pause.fill" : "play.fill") {
            player.toggle()
          }
        }
        SymbolButton("下一集", "forward.end.fill") { player.next() }.disabled(!player.canNext)
      }
      .tint(tint).accentColor(tint)
      .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 10)
      .background(.regularMaterial)
      .overlay(alignment: .top) {
        ProgressView(
          value: player.preparingCard.map { ListeningTime.fraction($0.positionMs ?? 0, of: $0.durationMs) }
            ?? ListeningTime.fraction(
              player.clockMs - player.range.lowerBound,
              of: player.range.upperBound - player.range.lowerBound
            )
        )
        .tint(tint)
        .scaleEffect(x: 1, y: 0.55).accessibilityHidden(true)
      }
    }
  }
}
