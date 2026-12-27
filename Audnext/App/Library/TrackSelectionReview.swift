import SwiftUI

struct QuickTrackSelection: View {
  let results: TrackResults
  let start: Int
  @Binding var selection: Set<ReaderID>

  var body: some View {
    let candidates = results.upcoming(from: start, excluding: selection)
    if let first = candidates.first {
      Menu {
        Section("从第 \(first.ordinal) 集起，跳过已选和已加入的内容") {
          let choices = [5, 10, 20, 50].filter { $0 <= candidates.count }
          ForEach(choices, id: \.self) { count in
            Button("加选 \(count) 集") { include(candidates.prefix(count)) }
          }
          if candidates.count < 50 && !choices.contains(candidates.count) {
            Button("加选余下 \(candidates.count) 集") { include(candidates[...]) }
          }
        }
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "text.badge.plus").accessibilityHidden(true)
          Text("快选")
        }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }
      .accessibilityHint("从第 \(first.ordinal) 集起加选，已有勾选会保留")
    }
  }

  private func include(_ tracks: ArraySlice<Track>) {
    selection.formUnion(tracks.map(\.id))
  }
}

/// Show all selected episodes, including ones outside the current search.
/// Removing a check here never deletes an existing download or list entry.
struct TrackSelectionReview: View {
  @Environment(\.dismiss) private var dismiss
  let timeline: Timeline
  let sizes: [ReaderID: Int64]
  @Binding var selection: Set<ReaderID>
  var body: some View {
    let review = TrackReview(timeline: timeline, selected: selection, sizes: sizes)
    NavigationStack {
      List {
        Section {
          LabeledContent("已选", value: "\(review.tracks.count) 集")
          LabeledContent("原速总时长", value: ListeningTime.clock(review.durationMs))
          if let estimate = review.bytes { LabeledContent("预计下载", value: bytes(estimate)) }
        } footer: {
          Text("包含其他搜索结果中勾选的单集。点减号取消勾选，已有下载和书单不会改变。")
        }
        Section("按专辑顺序") {
          ForEach(review.tracks) { track in
            HStack(spacing: 10) {
              Text("\(track.ordinal)").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
              VStack(alignment: .leading, spacing: 5) {
                Text(track.title).font(.body).foregroundStyle(Color.ink)
                let size = sizes[track.id].map { " · " + bytes($0) } ?? ""
                Text(ListeningTime.clock(track.durationMs) + size)
                  .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
              }
              Spacer(minLength: 0)
              SymbolButton("取消勾选第 \(track.ordinal) 集", "minus.circle") {
                selection.remove(track.id)
                if selection.isEmpty { dismiss() }
              }.buttonStyle(.borderless)
            }
          }
        }
      }
      .scrollContentBackground(.hidden)
      .readerPage("核对已选单集")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
  }
}
