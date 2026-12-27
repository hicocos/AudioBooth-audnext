import SwiftUI

struct ShareBookSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let book: BookDetail
  @State private var point: Position?
  @State private var include = false

  init(book: BookDetail, at time: Int64) {
    self.book = book
    let captured = book.timeline.flatMap { time > 0 && time < $0.durationMs ? $0.position(at: time) : nil }
    _point = State(initialValue: captured)
  }

  var body: some View {
    let link = BookLink(origin: reader.site.origin, item: book.id, point: include ? point : nil)
    NavigationStack {
      Form {
        Section {
          Text(book.title).font(.headline)
          if let point {
            Toggle("附带收听位置 \(ListeningTime.clock(point.bookMs))", isOn: $include)
          }
        }
        if let url = link.address {
          Section {
            Text(url.absoluteString).textSelection(.enabled).font(.footnote).foregroundStyle(Color.muted)
            Button("复制链接", systemImage: "doc.on.doc") {
              UIPasteboard.general.string = url.absoluteString
              reader.message = include ? "已复制带收听位置的链接。" : "已复制书籍链接。"
              dismiss()
            }
            ShareLink(item: url, subject: Text(book.title)) {
              Label("选择分享方式", systemImage: "square.and.arrow.up")
            }
          } footer: {
            Text("链接包含站点地址和书目编号。接收者需要在该站点登录，并拥有相应权限。")
          }
        }
      }
      .navigationTitle("分享书籍")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
  }
}
