import SwiftUI

struct FeedbackScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var store = PageStore<Feedback>()
  @State private var composing = false
  @State private var removing: Feedback?
  @State private var problem: String?

  var body: some View {
    List {
      Button("写反馈", systemImage: "square.and.pencil") { composing = true }
      if let problem { StatusLine(problem) }
      ForEach(store.items) { entry in
        row(entry)
          .swipeActions {
            if entry.revision != nil {
              Button("移除", role: .destructive) { removing = entry }
            }
          }
      }
      PageFooter(store: store, empty: "暂无反馈") { more in await load(more) }
        .listRowSeparator(.hidden)
    }
    .listStyle(.plain)
    .readerPage("我的反馈")
    .task(id: reader.feedbackRevision) { await load(false) }
    .refreshable { await load(false) }
    .sheet(isPresented: $composing) { FeedbackComposer() }
    .confirmationDialog(
      "从列表中移除这条反馈？",
      isPresented: Binding(
        get: { removing != nil },
        set: { if !$0 { removing = nil } }
      ),
      titleVisibility: .visible,
      presenting: removing
    ) { entry in
      Button("移除", role: .destructive) { Task { await remove(entry) } }
    } message: { _ in
      Text("站点仍可处理这条反馈，收到新回复时会再次显示。")
    }
  }

  private func row(_ entry: Feedback) -> some View {
    let status = entry.status == "resolved" ? "已处理" : entry.status == "working" ? "处理中" : "待处理"
    let category = entry.category.flatMap(FeedbackCategory.init(rawValue:)) ?? .general
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(category.label).font(.subheadline.bold()).foregroundStyle(Color.forest)
        Spacer()
        Text(status).font(.caption.weight(.medium)).foregroundStyle(Color.muted)
      }
      Text(entry.message).textSelection(.enabled).lineSpacing(4).foregroundStyle(Color.ink)
      if let reply = entry.reply, !reply.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("站点回复").font(.caption.bold()).foregroundStyle(Color.forest)
          Text(reply).font(.subheadline).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13).background(Color.mist, in: RoundedRectangle(cornerRadius: 12))
      }
      HStack {
        Text(entry.updatedAt, format: .dateTime.year().month().day().hour().minute())
          .font(.caption).foregroundStyle(Color.muted)
        Spacer()
        if let item = entry.itemId {
          NavigationLink("相关专辑", value: ReaderRoute.book(item)).font(.caption.weight(.medium))
        }
      }
    }
    .padding(.vertical, 12)
  }

  private func load(_ more: Bool) async {
    await store.load(more: more) { cursor in try await reader.api.feedback(cursor: cursor) }
  }

  private func remove(_ entry: Feedback) async {
    problem = nil
    do { try await reader.api.hideFeedback(entry) } catch { problem = ReaderError.message(error) }
    await load(false)
  }
}

struct FeedbackComposer: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  let topic: FeedbackTopic?
  @State private var category: FeedbackCategory
  @State private var text: String
  @State private var problem: String?
  @State private var sending = false
  @State private var includeTime = false

  init(topic: FeedbackTopic? = nil, request: String? = nil) {
    self.topic = topic
    _category = State(
      initialValue: request != nil
        ? .request : topic?.playbackMs != nil ? .playback : topic != nil ? .metadata : .general
    )
    _text = State(initialValue: request ?? "")
  }

  private var message: String {
    let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard includeTime, !body.isEmpty, let ms = topic?.playbackMs else { return body }
    return body + "\n收听位置 " + ListeningTime.clock(ms)
  }

  private var canSend: Bool {
    !sending && reader.online && !message.isEmpty && message.unicodeScalars.count <= category.limit
      && (category != .request || reader.rules.bookRequests == true)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("类别", selection: $category) {
            ForEach(FeedbackCategory.allCases, id: \.self) { value in
              if value != .request || (reader.rules.bookRequests == true && topic == nil) {
                Text(value.label).tag(value)
              }
            }
          }
          if let topic {
            LabeledContent("关联专辑", value: topic.title)
            if let ms = topic.playbackMs {
              Toggle("附上收听位置 \(ListeningTime.clock(ms))", isOn: $includeTime)
            }
          }
        }
        Section {
          TextField(category == .request ? "第一行填写书名，可另起一行补充作者或演播者" : "写下想反馈的内容", text: $text, axis: .vertical)
            .lineLimit(5...12)
        } footer: {
          Text("\(message.unicodeScalars.count) / \(category.limit)")
        }
        if let problem { StatusLine(problem) }
        Section {
          LabeledContent("发送至", value: reader.rules.name)
        } footer: {
          Text("请勿填写密码、验证码等敏感信息。提交后可在“我的反馈”查看进度和回复。")
        }
      }
      .disabled(sending)
      .navigationTitle(category == .request ? "提交求书单" : "写反馈")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(sending) }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            Task { await send() }
          } label: {
            if sending { ProgressView() } else { Text("提交") }
          }.disabled(!canSend)
        }
      }
    }
    .interactiveDismissDisabled(sending)
  }

  private func send() async {
    guard canSend else { return }
    sending = true
    defer { sending = false }
    do {
      let form = try FeedbackForm(category: category, message: message, topic: topic)
      try await reader.api.sendFeedback(form)
      reader.feedbackRevision += 1
      reader.message = "已提交，可在“我的反馈”查看回复。"
      dismiss()
    } catch ReaderError.network {
      problem = "未能确认提交结果，请先在“我的反馈”查看，避免重复提交。"
    } catch { problem = ReaderError.message(error) }
  }
}
