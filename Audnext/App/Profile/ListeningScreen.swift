import Charts
import SwiftUI

struct ListeningScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var days = 7
  @State private var report: ListeningReport?
  @State private var problem: String?
  @State private var request = ReaderID()

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        Picker("统计周期", selection: $days) {
          Text("今天").tag(1)
          Text("近 7 天").tag(7)
          Text("近 30 天").tag(30)
        }.pickerStyle(.segmented)
        if let problem { StatusLine(problem) { Task { await load() } } }
        if let report, report.days == days {
          VStack(alignment: .leading, spacing: 14) {
            Text("收听时长").font(.subheadline).foregroundStyle(Color.muted)
            Text(duration(report.totals.listenedMs)).font(.title.bold()).foregroundStyle(Color.ink)
            HStack {
              Text("共听 \(report.totals.books) 本")
              Spacer()
              Text("上期 \(duration(report.previous.listenedMs))")
            }
            .font(.caption).foregroundStyle(Color.muted)
            ListeningBars(report: report)
            Text("按 \(report.timeZone) 统计 · 以已确认的收听时长为准")
              .font(.caption2).foregroundStyle(Color.muted)
          }.readerCard()
          if report.top.isEmpty {
            ContentUnavailableView("本期还没有收听记录", systemImage: "headphones")
          } else {
            SectionTitle("听得最多")
            ForEach(report.top) { item in
              NavigationLink(value: ReaderRoute.book(item.id)) {
                HStack(spacing: 12) {
                  VStack(alignment: .leading, spacing: 10) {
                    Text(item.title).font(.subheadline.bold()).foregroundStyle(Color.ink)
                    ProgressView(value: ListeningTime.fraction(item.listenedMs, of: report.top.first?.listenedMs))
                  }
                  Text(duration(item.listenedMs)).font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                  Image(systemName: "chevron.right").font(.caption2)
                }.padding(.vertical, 6)
              }
            }
          }
        } else if problem == nil {
          ProgressView().frame(maxWidth: .infinity).padding(.top, 70)
        }
      }.padding(20)
    }
    .readerPage("收听统计")
    .toolbar { NavigationLink("足迹日历", value: ReaderRoute.localHistory) }
    .task(id: reader.online ? days : 0) { await load() }
    .refreshable { await load() }
  }

  private func duration(_ ms: Int64) -> String { ms > 0 ? ListeningTime.duration(ms) : "0 分钟" }

  private func load() async {
    let id = ReaderID()
    request = id
    let requested = days
    guard reader.online else { problem = "联网后可查看已同步的收听统计。"; return }
    problem = nil
    do {
      let value = try await reader.api.listening(days: requested)
      guard request == id, requested == days, reader.active, !Task.isCancelled else { return }
      report = value
    } catch {
      guard request == id, requested == days, reader.active, !Task.isCancelled else { return }
      if (error as? ReaderError)?.removesPreview == true { report = nil }
      problem = ReaderError.message(error)
    }
  }
}

private struct ListeningBars: View {
  let report: ListeningReport
  @State private var point: Int?

  var body: some View {
    let step = max(1, report.series.count / 5)
    let labels = Array(stride(from: 0, to: report.series.count, by: step))
    VStack(alignment: .leading, spacing: 8) {
      if let point, report.series.indices.contains(point) {
        let sample = report.series[point]
        Text(sample.label + " · " + ListeningTime.clock(sample.listenedMs)).font(.caption.monospacedDigit())
      } else {
        Text("分钟").font(.caption).foregroundStyle(Color.muted)
      }
      Chart(Array(report.series.indices), id: \.self) { index in
        let sample = report.series[index]
        BarMark(x: .value("时间", index), y: .value("分钟", Double(sample.listenedMs) / 60_000))
          .foregroundStyle(point == index ? Color.rust : Color.forest)
          .cornerRadius(4)
          .accessibilityLabel(sample.label)
          .accessibilityValue(ListeningTime.clock(sample.listenedMs))
      }
      .chartXAxis {
        AxisMarks(values: labels) { value in
          AxisValueLabel {
            if let index = value.as(Int.self), report.series.indices.contains(index) {
              let title = report.series[index].label
              Text(report.days == 1 ? title : String(title.suffix(5))).font(.caption2)
            }
          }
        }
      }
      .chartXSelection(value: $point)
      .frame(height: 168)
    }
    .onChange(of: report.days) { point = nil }
  }
}
