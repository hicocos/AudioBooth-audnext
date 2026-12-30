import SwiftUI

struct BookDownload: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  var usingLocal = false
  var startMs: Int64? = nil
  @State private var starting = false
  @State private var picking = false

  var body: some View {
    if let version = book.mediaVersionId {
      Group {
        if let saved = reader.downloads.books[version] {
          DownloadActions {
            NavigationLink(value: ReaderRoute.downloads) {
              Label(reader.downloads.state(saved), systemImage: "arrow.down.circle")
            }
            if saved.canExtend && canDownload && !reader.downloads.waiting.contains(version)
              && reader.downloads.active != version
            {
              Button("追加下载") { picking = true }
            }
            if usingLocal {
              Button("在线播放", systemImage: "network") {
                reader.play(
                  PlayRequest(book.id, title: book.title, stream: reader.settings.preference),
                  preview: AlbumPreview(book, at: startMs)
                )
              }
            } else if saved.valid && reader.downloads.allowed {
              Button("本机播放", systemImage: "iphone") {
                reader.play(PlayRequest(book.id, title: book.title, download: version))
              }
            } else {
              NavigationLink("管理下载", value: ReaderRoute.downloads)
            }
          }
        } else if canDownload {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 34) { options.fixedSize(horizontal: true, vertical: false) }
            VStack(spacing: 4) { options }
          }
        }
      }
      .disabled(starting)
      .font(.subheadline.weight(.medium))
      .frame(maxWidth: .infinity, minHeight: 44)
      .sheet(isPresented: $picking) {
        if let timeline = book.timeline {
          TrackPicker(book: book, timeline: timeline, downloading: true, startMs: startMs)
        }
      }
    }
  }

  private var canDownload: Bool {
    reader.downloads.allowed && book.permissions.download && book.canPlay && reader.online
  }

  @ViewBuilder private var options: some View {
    Button {
      guard !starting else { return }
      starting = true
      Task {
        defer { starting = false }
        do {
          let result = try await reader.downloads.enqueue(book)
          reader.message = result.message()
        } catch { reader.message = ReaderError.message(error) }
      }
    } label: {
      Group {
        if starting { ProgressView() } else { Label("下载整本", systemImage: "arrow.down.circle") }
      }.frame(minHeight: 44)
    }
    if let timeline = book.timeline, timeline.tracks.count > 1 {
      Button {
        picking = true
      } label: {
        Label("选集下载", systemImage: "checklist").frame(minHeight: 44)
      }
    }
  }
}
