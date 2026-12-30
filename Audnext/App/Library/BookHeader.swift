import SwiftUI

/// Share the same header across a tap preview, a cached directory and the
/// fresh response so the artwork stays in place as details become available.
struct BookHeader: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.verticalSizeClass) private var vertical
  let preview: AlbumPreview
  let book: BookDetail?
  let browsing: Bool
  @State private var inspecting = false
  @Environment(\.readerGlass) private var glass
  @Environment(\.readerMotion) private var motion
  @Environment(\.readerBlack) private var black
  @Environment(\.colorScheme) private var scheme
  private var paper: Color { black && scheme == .dark ? .black : .paper }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        inspecting = true
      } label: {
        VStack(alignment: .leading, spacing: 0) {
          BookArtwork(cover: preview.cover, title: preview.title, size: 480, radius: 0, showFallbackTitle: false)
            .frame(height: vertical == .compact ? 128 : 232)
            .overlay {
              LinearGradient(
                stops: [
                  .init(color: .clear, location: 0.36),
                  .init(color: paper.opacity(0.44), location: 0.66),
                  .init(color: paper, location: 0.95),
                ],
                startPoint: .top,
                endPoint: .bottom
              )
            }
            .overlay { if glass && motion && vertical != .compact && preview.cover != nil { CoverGleam() } }
            .overlay(alignment: .topTrailing) {
              Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.footnote.weight(.medium)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(.black.opacity(0.42), in: Circle())
                .padding(14)
            }
          Text(preview.title).font(.title2.bold()).foregroundStyle(Color.ink)
            .lineLimit(type.isAccessibilitySize ? 4 : 3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, vertical == .compact ? -12 : -28)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(preview.title)
      .accessibilityHint("查看完整封面和书名")
      VStack(alignment: .leading, spacing: 6) {
        if let subtitle = book?.bibliography?.subtitle, !subtitle.isEmpty {
          Text(subtitle).font(.subheadline).foregroundStyle(Color.muted).lineLimit(2)
        }
        people(preview.authors, names: book?.authors ?? [], kind: .authors)
        people(preview.narrators, names: book?.narrators ?? [], kind: .narrators)
        if let names = book?.series, !names.isEmpty {
          people(names.map(\.name).joined(separator: "、"), names: names, kind: .series)
        }
        if preview.durationMs != nil || book != nil {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { numbers }
            VStack(alignment: .leading, spacing: 6) { numbers }
          }
          .font(.caption).foregroundStyle(Color.muted)
          .padding(.top, 2)
        }
      }
      .padding(.horizontal, 20).padding(.top, 8)
    }
    .multilineTextAlignment(.leading)
    .background(paper)
    .sheet(isPresented: $inspecting) { fullCover }
  }

  @ViewBuilder private var numbers: some View {
    Label(ListeningTime.duration(preview.durationMs), systemImage: "clock")
    if let genres = book?.bibliography?.genres, !genres.isEmpty {
      Text(genres.prefix(3).joined(separator: " · ")).lineLimit(2)
    }
  }

  private var fullCover: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          BookArtwork(cover: preview.cover, title: preview.title, size: 480, radius: 0, fit: true)
            .aspectRatio(1, contentMode: .fit).frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
          Text(preview.title).font(.title2.bold()).foregroundStyle(Color.ink)
          if let subtitle = book?.bibliography?.subtitle, !subtitle.isEmpty { Text(subtitle) }
          if !preview.authors.isEmpty { Text("作者  " + preview.authors) }
          if !preview.narrators.isEmpty { Text("演播  " + preview.narrators) }
          if let series = book?.series, !series.isEmpty { Text("系列  " + series.map(\.name).joined(separator: "、")) }
          numbers
        }
        .textSelection(.enabled).foregroundStyle(Color.muted).padding(20)
      }
      .readerPage("专辑封面")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { inspecting = false } }
      }
    }
    .presentationDragIndicator(.visible)
  }

  @ViewBuilder
  private func people(_ text: String, names: [NamedEntity], kind: EntityKind) -> some View {
    if !text.isEmpty {
      let label = Text(kind.label + "  " + text).font(.subheadline).lineLimit(2)
      if !reader.online || browsing || names.isEmpty {
        label.foregroundStyle(Color.muted)
      } else if names.count == 1, let first = names.first {
        NavigationLink(value: route(first, kind: kind)) { label }
      } else {
        Menu {
          ForEach(names) { name in NavigationLink(name.name, value: route(name, kind: kind)) }
        } label: {
          label
        }
      }
    }
  }

  private func route(_ person: NamedEntity, kind: EntityKind) -> ReaderRoute {
    .catalog(person.name, CatalogFilter(sort: kind == .series ? .volume : .title, entity: person.id, kind: kind))
  }
}
