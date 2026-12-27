import SwiftUI

/// The restore view knows the validated local identity, never the token. It
/// reads only purgeable previews, without navigation or playback actions.
struct RestoringScreen: View {
  let identity: ReaderIdentity?
  @State private var saved: HomePreview?
  @State private var covers: [ReaderID: UIImage] = [:]

  var body: some View {
    ZStack {
      ReaderBackdrop()
      ScrollView {
        VStack(spacing: 24) {
          Image("CloudMark").resizable().scaledToFit().frame(width: 92).accessibilityHidden(true)
          Text("Audnext").font(.system(.title, design: .rounded, weight: .semibold)).foregroundStyle(Color.forest)
          ProgressView("正在连接站点…")
          if let saved {
            VStack(alignment: .leading, spacing: 14) {
              HStack {
                Text("最近入库").font(.headline)
                Spacer()
                Text("上次缓存 · 共 \(saved.counts.readableItems) 本").lineLimit(1)
                  .font(.caption).foregroundStyle(Color.muted)
              }
              LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                alignment: .leading,
                spacing: 16
              ) {
                ForEach(saved.recentlyAdded.prefix(6)) { card in
                  VStack(alignment: .leading, spacing: 6) {
                    Rectangle().fill(Color.mist).aspectRatio(0.88, contentMode: .fit)
                      .overlay {
                        if let art = covers[card.id] {
                          Image(uiImage: art).resizable().scaledToFill()
                        } else {
                          Image(systemName: "book.closed").foregroundStyle(Color.forest)
                        }
                      }.clipShape(RoundedRectangle(cornerRadius: 12))
                    Text(card.title).font(.caption.bold()).lineLimit(1)
                  }
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).readerCard()
          }
        }.padding(.horizontal, 20).padding(.top, 68).padding(.bottom, 30)
      }.scrollBounceBehavior(.basedOnSize)
    }
    .task(id: identity?.deviceKey) {
      saved = nil
      covers = [:]
      guard let identity else { return }
      let settings = ReaderSettings(scope: identity.accountKey)
      guard !settings.privateLockScreen else { return }
      let disk = LibraryCache(identity: identity)
      guard let snapshot = await disk.preview(settings.library), !snapshot.recentlyAdded.isEmpty else { return }
      // Avoid flashing a second layout when the server is already ready.
      do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
      saved = snapshot
      for card in snapshot.recentlyAdded.prefix(6) {
        guard !Task.isCancelled else { return }
        guard let cover = card.cover, let data = await disk.cover(cover, size: 120),
          let image = try? await CoverStore.thumbnail(data, size: 240), !Task.isCancelled
        else { continue }
        covers[card.id] = image
      }
    }
  }
}
