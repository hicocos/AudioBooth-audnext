import SwiftUI

struct BookDownload: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookDetail
  @State private var starting = false

  var body: some View {
    if let version = book.mediaVersionId {
      if let saved = reader.downloads.books[version] {
        HStack {
          NavigationLink(value: ReaderRoute.downloads) {
            Label(reader.downloads.state(saved), systemImage: "arrow.down.circle")
          }
          Spacer()
          if saved.valid && reader.downloads.allowed {
            Button("本机播放", systemImage: "iphone") {
              reader.play(PlayRequest(book.id, title: book.title, download: version))
            }
          } else {
            NavigationLink("管理下载", value: ReaderRoute.downloads)
          }
        }.font(.subheadline.weight(.medium)).frame(minHeight: 42)
      } else if reader.downloads.allowed, book.permissions.download && book.canPlay && reader.online {
        Button {
          Task {
            starting = true
            defer { starting = false }
            do {
              try await reader.downloads.enqueue(book)
              reader.message = "已加入下载队列。"
            } catch { reader.message = ReaderError.message(error) }
          }
        } label: {
          if starting { ProgressView() } else { Label("下载整本", systemImage: "arrow.down.circle") }
        }
        .disabled(starting).font(.subheadline.weight(.medium))
        .frame(maxWidth: .infinity, minHeight: 44)
      }
    }
  }
}
