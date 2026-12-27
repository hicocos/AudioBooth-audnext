import SwiftUI

struct ListeningJournalScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var query = ""
  @State private var selected: String?
  @State private var synced = false
  @State private var samples: [String: Int64] = [:]
  @State private var problem: String?
  @State private var loading = false

  private var amounts: [String: Int64] {
    synced ? samples : reader.journal.days.mapValues { $0.reduce(Int64(0)) { $0 + $1.heard } }
  }

  private var matches: [String: [DayReading]] {
    let word = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return reader.journal.days
      .filter { selected == nil || $0.key == selected }
      .mapValues { rows in
        rows.filter {
          word.isEmpty || $0.title.localizedStandardContains(word)
            || $0.chapter?.localizedStandardContains(word) == true
        }
      }.filter { !$0.value.isEmpty }
  }

  var body: some View {
    let groups = matches
    let keys: [String] = groups.keys.sorted(by: >)
    return List {
      calendarSection
      if query.isEmpty && selected == nil, reader.settings.rememberBedtime, let record = reader.player.bedtime {
        Section { BedtimeHistory(record: record) }
      }
      if keys.isEmpty { ContentUnavailableView("没有符合条件的本机记录", systemImage: "clock") }
      ForEach(keys, id: \.self) { key in
        historySection(key, entries: groups[key] ?? [])
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("收听足迹")
    .searchable(text: $query, prompt: "搜索本机书名或章节")
    .task { await reader.journal.prepare() }
    .task(id: synced) { if synced { await load() } }
  }

  private var calendarSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("近 30 天").font(.headline)
          Spacer()
          Picker("足迹来源", selection: $synced) {
            Text("本机").tag(false)
            Text("已同步").tag(true)
          }.pickerStyle(.segmented).frame(maxWidth: 180)
        }
        if synced, let problem {
          StatusLine(problem) { Task { await load() } }
        } else if synced && loading {
          ProgressView().frame(maxWidth: .infinity, minHeight: 160)
        } else {
          FootprintCalendar(amounts: amounts, selected: $selected)
        }
        Text(synced ? "已同步时长包含其他设备。下方仅列出本机收听的书籍。" : "按本机实际收听时间统计。拖动进度和快进不计入时长。")
          .font(.caption).foregroundStyle(Color.muted)
      }.padding(.vertical, 8)
      if let selected {
        Button("查看全部日期", systemImage: "xmark.circle") { self.selected = nil }
          .accessibilityHint("取消 \(selected) 的筛选")
      }
      if let issue = reader.journal.problem { StatusLine(issue) }
    }
  }

  private func historySection(_ key: String, entries: [DayReading]) -> some View {
    Section {
      ForEach(entries) { entry in historyEntry(entry) }
    } header: {
      HStack {
        Text(key)
        Spacer()
        JournalRemoveButton(day: key)
      }
    }
  }

  private func historyEntry(_ entry: DayReading) -> some View {
    HStack {
      BookArtwork(cover: entry.cover, title: entry.title).frame(width: 52, height: 62)
      VStack(alignment: .leading, spacing: 5) {
        Text(entry.title).font(.headline).lineLimit(1)
        if let chapter = entry.chapter { Text(chapter).font(.subheadline).lineLimit(1) }
        Text("听了 \(ListeningTime.duration(entry.heard)) · \(ListeningTime.clock(entry.position.bookMs))")
          .foregroundStyle(Color.muted).font(.caption.monospacedDigit())
      }
      Spacer(minLength: 0)
      JournalPlayButton(item: entry.item, title: entry.title, point: entry.position)
    }.contextMenu {
      if reader.online
        || (reader.downloads.allowed && reader.downloads.books[entry.position.mediaVersionId]?.valid == true)
      {
        NavigationLink("专辑详情", value: ReaderRoute.book(entry.item, version: entry.position.mediaVersionId))
      }
    }
  }

  private func load() async {
    guard !loading else { return }
    problem = nil
    loading = true
    defer { loading = false }
    do {
      let result = try await reader.api.listening(days: 30)
      guard !Task.isCancelled else { return }
      samples = try result.byDate()
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }
}

private struct JournalRemoveButton: View {
  @Environment(ReaderContext.self) private var reader
  let day: String
  @State private var removing = false

  var body: some View {
    Button("清除当天记录", systemImage: "trash") { removing = true }
      .buttonStyle(.borderless).labelStyle(.iconOnly)
      .confirmationDialog("清除 \(day) 的全部本机收听记录？", isPresented: $removing, titleVisibility: .visible) {
        Button("清除当天记录", role: .destructive) {
          do { try reader.journal.remove(day: day) } catch { reader.message = ReaderError.message(error) }
        }
      } message: {
        Text("不会影响续听位置、站点统计或待同步记录。")
      }
  }
}

private struct FootprintCalendar: View {
  let amounts: [String: Int64]
  @Binding var selected: String?
  private var dates: [Date] {
    let calendar = Calendar(identifier: .gregorian)
    let day = calendar.startOfDay(for: Date())
    return (-29...0).compactMap { calendar.date(byAdding: .day, value: $0, to: day) }
  }

  var body: some View {
    let dates = dates
    let calendar = Calendar(identifier: .gregorian)
    let leading = (calendar.component(.weekday, from: dates.first ?? Date()) + 5) % 7
    let total = dates.reduce(Int64(0)) { $0 + amounts[ListeningJournal.key($1), default: 0] }
    let maximum = max(1, amounts.values.max() ?? 0)
    VStack(alignment: .leading, spacing: 12) {
      Text("\(selected ?? "累计") · \(ListeningTime.clock(selected.map { amounts[$0, default: 0] } ?? total))")
        .font(.title3.bold().monospacedDigit()).foregroundStyle(Color.forest)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
        ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) {
          Text($0).font(.caption).foregroundStyle(Color.muted)
        }
        ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 30) }
        ForEach(dates, id: \.self) { date in
          let key = ListeningJournal.key(date)
          let day = calendar.component(.day, from: date)
          let ms = amounts[key, default: 0]
          let intensity = ListeningTime.fraction(ms, of: maximum)
          Button {
            selected = selected == key ? nil : key
          } label: {
            Text(day == 1 ? "\(calendar.component(.month, from: date))月" : "\(day)")
              .font(.caption.monospacedDigit()).minimumScaleFactor(0.7)
              .frame(maxWidth: .infinity, minHeight: 32)
              .foregroundStyle(selected == key ? Color.onForest : Color.ink)
              .background(
                selected == key
                  ? Color.forest : (ms == 0 ? Color.paper : Color.forest.opacity(0.14 + 0.36 * intensity)),
                in: RoundedRectangle(cornerRadius: 8)
              )
          }.buttonStyle(.plain)
            .accessibilityLabel(key).accessibilityValue(ListeningTime.clock(ms))
            .accessibilityAddTraits(selected == key ? .isSelected : [])
        }
      }
    }
  }
}

struct JournalPlayButton: View {
  @Environment(ReaderContext.self) private var reader
  let item: ReaderID
  let title: String
  let point: Position

  var body: some View {
    let copy = reader.downloads.books[point.mediaVersionId]
    let available =
      reader.downloads.allowed && copy?.valid == true && copy?.book.id == item
      && copy?.manifest.timeline.contains(point) == true
    SymbolButton("从 \(ListeningTime.clock(point.bookMs)) 继续收听 \(title)", "play.circle.fill") {
      reader.play(
        PlayRequest(item, title: title, position: point, download: reader.online ? nil : point.mediaVersionId)
      )
    }
    .buttonStyle(.borderless)
    .disabled(!reader.rules.webPlayback || (!reader.online && !available))
  }
}
