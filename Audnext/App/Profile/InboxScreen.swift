import SwiftUI

struct InboxScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var unread = false
  @State private var items: [SiteNotice] = []
  @State private var selected: SiteNotice?
  @State private var loading = false
  @State private var more = false
  @State private var problem: String?
  @State private var request = ReaderID()
  @State private var marking = false

  var body: some View {
    List {
      Toggle("仅看未读", isOn: $unread)
      if let problem { StatusLine(problem) { Task { await load() } } }
      ForEach(items) { item in
        Button {
          selected = item
        } label: {
          HStack(spacing: 14) {
            Image(systemName: item.kind == "message" ? "envelope" : "text.bubble")
              .foregroundStyle(item.readAt == nil ? Color.forest : Color.muted)
              .frame(width: 38, height: 38).background(Color.mist, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
              Text(item.label).font(.body.weight(item.readAt == nil ? .semibold : .regular))
                .lineLimit(2).foregroundStyle(Color.ink)
              Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                .font(.caption).foregroundStyle(Color.muted)
            }
            Spacer()
            if item.readAt == nil { Circle().fill(Color.forest).frame(width: 8, height: 8).accessibilityLabel("未读") }
          }
          .padding(.vertical, 7).contentShape(Rectangle())
        }
      }
      if loading {
        ProgressView().frame(maxWidth: .infinity)
      } else if more {
        Button("加载更早的消息") { Task { await load(append: true) } }
      } else if items.isEmpty && problem == nil {
        ContentUnavailableView(unread ? "没有未读消息" : "暂无消息", systemImage: "envelope.open")
      }
    }
    .listStyle(.plain)
    .readerPage("站内消息")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("全部标为已读", systemImage: "envelope.open") {
            if let boundary = items.first?.id { Task { await readThrough(boundary) } }
          }
          .disabled(loading || marking || items.isEmpty || reader.unread == 0)
          NavigationLink(value: ReaderRoute.feedback) {
            Label("我的反馈", systemImage: "text.bubble")
          }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("管理消息")
      }
    }
    .task(id: unread) {
      items = []; await load()
    }
    .refreshable { await load() }
    .sheet(item: $selected) { notice in
      NoticeSheet(notice: notice) {
        if unread {
          items.removeAll { $0.id == notice.id }
        } else if let index = items.firstIndex(where: { $0.id == notice.id }) {
          items[index].readAt = Date()
        }
        Task { await reader.refreshUnread() }
      }
    }
  }

  private func readThrough(_ boundary: ReaderID) async {
    guard !marking else { return }
    marking = true
    defer { marking = false }
    do {
      try await reader.api.markReadThrough(boundary, messages: reader.rules.siteMessages == true)
      await load()
    } catch { problem = ReaderError.message(error) }
  }

  private func load(append: Bool = false) async {
    let id = ReaderID()
    request = id
    loading = true
    defer { if id == request { loading = false } }
    do {
      let results = try await reader.api.notices(
        messages: reader.rules.siteMessages == true,
        unread: unread,
        after: append ? items.last?.id : nil
      )
      guard id == request, !Task.isCancelled else { return }
      var seen = Set<ReaderID>()
      if append { seen.formUnion(items.map(\.id)) }
      let fresh = results.filter { seen.insert($0.id).inserted }
      more = !fresh.isEmpty && results.count == 50
      if append { items.append(contentsOf: fresh) } else { items = fresh }
      problem = nil
      if !append { await reader.refreshUnread() }
    } catch { if !Task.isCancelled, id == request { problem = ReaderError.message(error) } }
  }
}

private struct NoticeSheet: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let notice: SiteNotice
  let didRead: @MainActor () -> Void
  @State private var content: NoticeContent?
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let content {
            Text(content.title).font(.title2.bold())
            Text(notice.createdAt, format: .dateTime.year().month().day().hour().minute())
              .font(.caption).foregroundStyle(Color.muted)
            Text(content.text).lineSpacing(5).textSelection(.enabled)
            if let reply = content.reply {
              Divider()
              Text("站点回复").font(.headline)
              Text(reply).lineSpacing(5).textSelection(.enabled)
            }
          } else if problem == nil {
            ProgressView()
          }
          if let problem { StatusLine(problem) { Task { await open() } } }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
      }
      .readerPage("消息详情")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
      .task { await open() }
    }
  }

  private func open() async {
    problem = nil
    do {
      content = try await reader.api.content(notice)
      try Task.checkCancellation()
      if notice.readAt == nil {
        try await reader.api.markRead(notice.id)
        didRead()
      }
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }
}
