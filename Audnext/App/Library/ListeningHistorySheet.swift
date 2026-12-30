import SwiftUI

struct ListeningHistorySheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let book: BookDetail
  @State private var store = PageStore<ListeningEntry>()

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(ListeningSpan.grouped(store.items)) { span in
            entry(span)
          }
          PageFooter(store: store, empty: "还没有收听记录") { more in await load(more) }
        } header: {
          Text(book.title)
        } footer: {
          Text("按实际收听时间排列，连续收听的片段会合并显示。跳转和快进不计入时长。")
        }
      }
      .scrollContentBackground(.hidden)
      .readerPage("收听记录")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
      .task { await load(false) }
      .refreshable { await load(false) }
    }
  }

  private func entry(_ span: ListeningSpan) -> some View {
    let canLocate = book.timeline?.contains(span.start) == true && book.timeline?.contains(span.end) == true
    let label = canLocate ? book.timeline?.chapter(at: span.start.bookMs)?.title : "旧版音频"
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(span.time, format: .dateTime.month().day().hour().minute()).font(.caption)
        Spacer()
        Text(span.device == reader.api.identity.deviceId ? "这台 iPhone" : "其他设备").font(.caption)
      }.foregroundStyle(Color.muted)
      Text(label ?? book.title).font(.headline).foregroundStyle(Color.ink).lineLimit(2)
      HStack {
        Text("\(ListeningTime.clock(span.start.bookMs)) – \(ListeningTime.clock(span.end.bookMs))")
          .monospacedDigit()
        Spacer()
        Text("听了 \(ListeningTime.duration(span.heard))")
      }.font(.caption).foregroundStyle(Color.muted)
      if canLocate && reader.rules.webPlayback && book.canPlay {
        HStack {
          Button("重听这一段") { play(span.start) }
          Spacer()
          if span.end.bookMs < (book.durationMs ?? 0) {
            Button("从结尾继续") { play(span.end) }
          }
        }.font(.subheadline.weight(.medium)).buttonStyle(.borderless)
      }
    }.padding(.vertical, 6)
  }

  private func play(_ position: Position) {
    dismiss()
    reader.play(PlayRequest(book.id, title: book.title, position: position), preview: AlbumPreview(book))
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { cursor in try await reader.api.listeningHistory(item: book.id, cursor: cursor) }
  }
}
