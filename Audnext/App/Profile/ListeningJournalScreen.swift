import SwiftUI

struct ListeningJournalScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var query = ""
  @State private var selected: String?
  @State private var synced = false
  @State private var samples: [String: Int64] = [:]
  @State private var sampleZone = TimeZone.current
  @State private var problem: String?
  @State private var loading = false
  @State private var request = ReaderID()
  @State private var prepared = false
  @State private var result: JournalSearch.Result?

  private var amounts: [String: Int64] {
    synced ? samples : result?.amounts ?? [:]
  }

  var body: some View {
    let input = prepared ? JournalSearch(text: query, revision: reader.journal.historyRevision) : nil
    let waiting = input == nil || result?.input != input
    let keys = result?.dates(for: selected) ?? []
    return List {
      calendarSection
      if query.isEmpty && selected == nil, reader.settings.rememberBedtime, let record = reader.player.bedtime {
        Section { BedtimeHistory(record: record) }
      }
      if waiting && result == nil { ProgressView("正在整理收听足迹") }
      if !waiting && keys.isEmpty { ContentUnavailableView("没有符合条件的本机记录", systemImage: "clock") }
      ForEach(keys, id: \.self) { key in
        historySection(key, entries: result?.groups[key] ?? [])
      }.disabled(waiting)
    }
    .scrollContentBackground(.hidden)
    .readerPage("收听足迹")
    .searchable(text: $query, prompt: "搜索本机书名或章节")
    .task {
      await reader.journal.prepare()
      if !Task.isCancelled { prepared = true }
    }
    .task(id: input) {
      guard let input, result?.input != input else { return }
      if !input.text.isEmpty && input.text != result?.input.text {
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      }
      guard let snapshot = try? await input.results(reader.journal.days), !Task.isCancelled,
        input.revision == reader.journal.historyRevision
      else { return }
      result = snapshot
    }
    .task(id: synced && reader.online) {
      if synced && reader.online { await load() } else { request = ReaderID(); loading = false }
    }
    .refreshable {
      if synced { await load() } else { reader.player.checkpoint() }
    }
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
        if synced && !reader.online {
          Text(samples.isEmpty ? "联网后可读取已同步足迹。" : "当前离线，显示上次读取的足迹。")
            .font(.subheadline).foregroundStyle(Color.muted)
        } else if synced, let problem {
          StatusLine(samples.isEmpty ? problem : "更新失败，暂时显示上次读取的足迹。") { Task { await load() } }
        }
        if synced ? !samples.isEmpty : result != nil {
          let zone = synced ? sampleZone : .current
          TimelineView(.everyMinute) { moment in
            FootprintCalendar(amounts: amounts, date: moment.date, zone: zone, selected: $selected)
              .onChange(of: ListeningJournal.key(moment.date, zone: zone)) {
                if synced && reader.online { Task { await load() } }
              }
          }
        } else if loading {
          ProgressView().frame(maxWidth: .infinity, minHeight: 160)
        }
        Text(synced ? "已同步时长按 \(sampleZone.identifier) 统计，包含其他设备。下方仅列出同日期的本机记录。" : "按本机实际收听时间统计。拖动进度和快进不计入时长。")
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
        NavigationLink(
          "专辑详情",
          value: ReaderRoute.book(
            entry.item,
            version: reader.online ? nil : entry.position.mediaVersionId,
            preview:
              AlbumPreview(
                id: entry.item,
                title: entry.title,
                version: entry.position.mediaVersionId,
                cover: entry.cover,
                position: entry.position.bookMs
              )
          )
        )
      }
    }
  }

  private func load() async {
    guard reader.online, synced else { return }
    let token = ReaderID()
    request = token
    problem = nil
    loading = true
    defer { if token == request { loading = false } }
    do {
      let result = try await reader.api.listening(days: 30)
      guard token == request && !Task.isCancelled else { return }
      samples = try result.byDate()
      sampleZone = TimeZone(identifier: result.timeZone) ?? .current
    } catch {
      guard token == request && !Task.isCancelled else { return }
      if (error as? ReaderError)?.removesPreview == true { samples = [:] }
      problem = ReaderError.message(error)
    }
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
  let date: Date
  let zone: TimeZone
  @Binding var selected: String?
  @Environment(\.dynamicTypeSize) private var type
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    @Bindable var settings = reader.settings
    let goal = settings.dailyGoalMinutes
    let period = ListeningPeriod(amounts: amounts, minutes: goal, ending: date, zone: zone)
    let dates = period.dates
    let calendar = Self.calendar(zone)
    let leading = (calendar.component(.weekday, from: dates.first ?? Date()) + 5) % 7
    let maximum = period.maximum
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 14) {
        GoalRing(heard: period.today, minutes: goal)
        VStack(alignment: .leading, spacing: 5) {
          Text("今天 " + ListeningTime.clock(period.today)).font(.headline.monospacedDigit())
          if goal > 0 {
            Text(goalHint(heard: period.today, minutes: goal)).font(.caption).foregroundStyle(Color.muted)
          }
          Picker("每日目标", selection: $settings.dailyGoalMinutes) {
            ForEach(ReaderSettings.goals, id: \.self) { value in
              Text(value == 0 ? "设置每日目标" : "每日 \(value) 分钟").tag(value)
            }
          }.pickerStyle(.menu).labelsHidden().accessibilityLabel("每日收听目标")
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 4)
      Divider()
      Text("\(selected ?? "累计") · " + ListeningTime.clock(selected.map { amounts[$0, default: 0] } ?? period.total))
        .font(.title3.bold().monospacedDigit()).foregroundStyle(Color.forest)
      Text(
        "收听 \(period.activeDays) 天" + (goal > 0 ? " · 达标 \(period.targetDays) 天" : "")
          + " · 日均 " + ListeningTime.clock(period.total / 30)
      )
      .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
        ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) {
          Text($0).font(.caption).foregroundStyle(Color.muted)
        }
        ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: type.isAccessibilitySize ? 44 : 32) }
        ForEach(dates, id: \.self) { date in
          let key = ListeningJournal.key(date, zone: zone)
          let day = calendar.component(.day, from: date)
          let ms = amounts[key, default: 0]
          let intensity = ListeningTime.fraction(ms, of: maximum)
          let reached = goal > 0 && ms >= period.goal
          Button {
            selected = selected == key ? nil : key
          } label: {
            Text(day == 1 ? "\(calendar.component(.month, from: date))月" : "\(day)")
              .font(.caption.monospacedDigit()).minimumScaleFactor(0.7)
              .frame(maxWidth: .infinity, minHeight: type.isAccessibilitySize ? 44 : 32)
              .foregroundStyle(selected == key ? Color.onForest : Color.ink)
              .background(
                selected == key
                  ? Color.forest : (ms == 0 ? Color.paper : Color.forest.opacity(0.14 + 0.36 * intensity)),
                in: RoundedRectangle(cornerRadius: 8)
              )
          }.buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
              if reached {
                Circle().fill(Color.rust).frame(width: 6, height: 6).padding(2).accessibilityHidden(true)
              }
            }
            .accessibilityLabel(key).accessibilityValue(ListeningTime.clock(ms) + (reached ? "，目标已达成" : ""))
            .accessibilityAddTraits(selected == key ? .isSelected : [])
        }
      }
      DisclosureGroup("收听规律") {
        VStack(alignment: .leading, spacing: 10) {
          LabeledContent("最近 7 天", value: ListeningTime.clock(period.latestWeek))
          LabeledContent("此前 7 天", value: ListeningTime.clock(period.priorWeek))
          LabeledContent("近 30 天最长连续收听", value: "\(period.longestStreak) 天")
          if let key = period.mostListenedDay {
            Button {
              selected = selected == key ? nil : key
            } label: {
              LabeledContent("听得最多的一天", value: "\(key) · " + ListeningTime.clock(period.maximum))
            }.buttonStyle(.borderless)
          }
        }.font(.subheadline.monospacedDigit()).padding(.top, 10)
      }.font(.subheadline.weight(.medium))
    }
  }

  private static func calendar(_ zone: TimeZone) -> Calendar {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = zone
    return value
  }
}

struct JournalPlayButton: View {
  @Environment(ReaderContext.self) private var reader
  let item: ReaderID
  let title: String
  let point: Position

  var body: some View {
    let available = reader.online || reader.downloads.hasPosition(point, item: item)
    if !available {
      Image(systemName: "icloud.slash").foregroundStyle(Color.muted).frame(width: 44, height: 44)
        .accessibilityLabel("此位置无可用的本机音频")
    } else {
      SymbolButton("从 \(ListeningTime.clock(point.bookMs)) 继续收听 \(title)", "play.circle.fill") {
        reader.play(
          PlayRequest(item, title: title, position: point, download: reader.online ? nil : point.mediaVersionId)
        )
      }
      .buttonStyle(.borderless)
      .disabled(!reader.rules.webPlayback)
    }
  }
}

struct DailyListeningCard: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    TimelineView(.everyMinute) { moment in
      let key = ListeningJournal.key(moment.date)
      let amount = reader.journal.days[key]?.listenedMs ?? 0
      let goal = reader.settings.dailyGoalMinutes
      NavigationLink(value: ReaderRoute.localHistory) {
        HStack(spacing: 12) {
          GoalRing(heard: amount, minutes: goal)
          VStack(alignment: .leading, spacing: 5) {
            Text("今日收听 · 本机").font(.caption.weight(.medium)).foregroundStyle(Color.muted)
            Text(ListeningTime.clock(amount)).font(.title3.bold().monospacedDigit()).foregroundStyle(Color.ink)
            Text(goalHint(heard: amount, minutes: goal)).font(.caption).foregroundStyle(Color.muted)
          }
          Spacer(minLength: 2)
          Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Color.muted)
        }.multilineTextAlignment(.leading).contentShape(Rectangle()).readerCard(inset: 16)
      }.buttonStyle(.plain).task(id: key) { reader.journal.loadToday(moment.date) }
    }
  }
}

private func goalHint(heard: Int64, minutes: Int) -> String {
  guard minutes > 0 else { return "查看足迹与每日目标" }
  let remaining = Int64(minutes) * 60_000 - heard
  if remaining <= 0 { return "已完成今天的 \(minutes) 分钟目标" }
  return "距 \(minutes) 分钟目标还差 " + ListeningTime.clock(remaining)
}

private struct GoalRing: View {
  let heard: Int64
  let minutes: Int
  var body: some View {
    let fraction = ListeningTime.fraction(heard, of: Int64(minutes) * 60_000)
    ZStack {
      Circle().stroke(Color.foam, lineWidth: 5)
      Circle().trim(from: 0, to: fraction)
        .stroke(Color.forest, style: StrokeStyle(lineWidth: 5, lineCap: .round))
        .rotationEffect(.degrees(-90))
      Image(systemName: fraction == 1 ? "checkmark" : "headphones").font(.title3.weight(.semibold))
        .foregroundStyle(Color.forest)
    }.frame(width: 47, height: 47).accessibilityHidden(true)
  }
}
