import SwiftUI

struct BookArtwork: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerGlass) private var glass
  let cover: Cover?
  let title: String
  var size = 240
  var radius: CGFloat = 12
  var fit = false
  var showFallbackTitle = true
  @State private var artwork: UIImage?
  @State private var displayed: Cover?
  @State private var edge: Color?

  private struct ArtworkKey: Equatable {
    let cover: Cover?
    let size: Int
    let online: Bool
    let color: Bool
  }

  private var thumbnail: UIImage? {
    if displayed == cover, let artwork { return artwork }
    return reader.covers.preview(cover)
  }

  private var fallback: some View {
    let seed = title.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF }
    let hue = [0.48, 0.56, 0.09, 0.35, 0.68, 0.04, 0.75][seed % 7]
    return LinearGradient(
      colors: [
        Color(hue: hue, saturation: 0.57, brightness: 0.64), Color(hue: hue, saturation: 0.49, brightness: 0.32),
      ],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    .overlay {
      GeometryReader { geometry in
        let unit = min(geometry.size.width, geometry.size.height)
        if showFallbackTitle {
          VStack(alignment: .leading, spacing: unit * 0.05) {
            Text(String(title.prefix(15)))
              .font(.system(size: unit * 0.16, weight: .semibold, design: .serif))
              .minimumScaleFactor(0.68).lineLimit(3)
            Spacer(minLength: 0)
            Image(systemName: "waveform")
              .font(.system(size: unit * 0.18, weight: .light)).opacity(0.75)
          }
          .foregroundStyle(.white)
          .padding(unit * 0.12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
          Image(systemName: "waveform").font(.system(size: unit * 0.28, weight: .thin))
            .foregroundStyle(.white.opacity(0.75))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
  }

  var body: some View {
    let color = glass && !fit && size >= 240 && size < 480 && reader.settings.followCover
    Rectangle().fill(fit ? Color.clear : Color.mist)
      .overlay {
        if let artwork = thumbnail {
          GeometryReader { geometry in
            Image(uiImage: artwork).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
              .frame(width: geometry.size.width, height: geometry.size.height)
          }
        } else {
          fallback
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
      .overlay {
        if !fit, radius > 0 {
          let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
          if color, displayed == cover, let edge {
            shape.strokeBorder(
              LinearGradient(
                colors: [.white.opacity(0.46), edge.opacity(0.32), edge.opacity(0.65)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              ),
              lineWidth: 1
            )
          } else {
            shape.strokeBorder(.black.opacity(0.07), lineWidth: 0.5)
          }
        }
      }
      .accessibilityHidden(true)
      .task(id: ArtworkKey(cover: cover, size: size, online: reader.online, color: color)) {
        if displayed != cover { edge = nil }
        displayed = cover
        artwork = reader.covers.cached(cover, size: size)
        guard let cover else { return }
        if artwork == nil {
          let next = try? await reader.covers.image(cover, size: size)
          guard !Task.isCancelled else { return }
          artwork = next
        }
        if color, artwork != nil {
          let tint = await reader.covers.tint(cover, size: size)
          if !Task.isCancelled { edge = tint }
        }
      }
  }
}

struct BookTile: View {
  @State private var source = ReaderID()
  @Environment(\.coverSpace) private var coverSpace
  let book: BookSummary
  var search: LibrarySearch?

  var body: some View {
    NavigationLink(
      value: ReaderRoute.book(
        book.id,
        search: search,
        preview: AlbumPreview(book),
        source: coverSpace == nil ? nil : source
      )
    ) {
      VStack(alignment: .leading, spacing: 8) {
        BookArtwork(cover: book.cover, title: book.title, size: 360)
          .aspectRatio(0.82, contentMode: .fit)
          .overlay(alignment: .bottomTrailing) {
            if book.card?.completed == true {
              Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.forest)
                .padding(7).accessibilityLabel("已听完")
            }
          }
          .shadow(color: Color.black.opacity(0.08), radius: 5, y: 3)
          .modifier(CoverSource(id: source, radius: 12))
        VStack(alignment: .leading, spacing: 3) {
          Text(book.title).lineLimit(2).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
          Text(book.author).lineLimit(1).font(.caption).foregroundStyle(Color.muted)
        }
      }
      .multilineTextAlignment(.leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .contextMenu { BookActions(book: book) }
  }
}

struct BookActions: View {
  @Environment(ReaderContext.self) private var reader
  let book: BookSummary

  var body: some View {
    if reader.rules.webPlayback && book.availability == "available" {
      Button("播放", systemImage: "play.fill") {
        reader.play(PlayRequest(book.id, title: book.title), preview: AlbumPreview(book))
      }
    }
    if let favorite = reader.library.favorites[book.id] ?? book.card?.favorite {
      Button(favorite ? "移出书架" : "加入书架", systemImage: favorite ? "books.vertical.fill" : "books.vertical") {
        Task {
          do { try await reader.library.setFavorite(!favorite, item: book.id) } catch {
            reader.message = ReaderError.message(error)
          }
        }
      }
      .disabled(reader.library.changing.contains(CollectionMember(book.id)))
    }
  }
}

struct BookRow: View {
  @State private var source = ReaderID()
  @Environment(\.coverSpace) private var coverSpace
  @Environment(ReaderContext.self) private var reader
  let item: ReaderID
  let title: String
  let subtitle: String
  let cover: Cover?
  var time: Int64?
  var duration: Int64?
  var playable = false
  var version: ReaderID?
  var card: AlbumPreview?
  var search: LibrarySearch?

  var preview: AlbumPreview {
    card ?? AlbumPreview(id: item, title: title, version: version, cover: cover, duration: duration, position: time)
  }

  var body: some View {
    HStack(spacing: 10) {
      NavigationLink(
        value: ReaderRoute.book(
          item,
          version: version,
          search: search,
          preview: preview,
          source: coverSpace == nil ? nil : source
        )
      ) {
        HStack(spacing: 14) {
          BookArtwork(cover: cover, title: title, radius: 10).frame(width: 61, height: 72)
            .modifier(CoverSource(id: source, radius: 10))
          VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundStyle(Color.ink).font(.body.weight(.medium)).lineLimit(2)
            if !subtitle.isEmpty {
              Text(subtitle).font(.caption).foregroundStyle(Color.muted).lineLimit(2)
            }
            if let time, let duration, duration > 0 {
              HStack {
                ProgressView(value: ListeningTime.fraction(time, of: duration)).frame(maxWidth: 100)
                Text(ListeningTime.percent(time, of: duration))
                  .font(.caption2.monospacedDigit()).foregroundStyle(Color.muted)
              }
            }
          }
          Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
      if playable {
        SymbolButton("播放 \(title)", "play.fill") {
          reader.settings.remember(search)
          reader.play(PlayRequest(item, title: title, download: version), preview: preview)
        }
        .background(Color.foam, in: Circle())
        .contextMenu {
          QueueActions(entries: { [PlayRequest(item, title: title, download: version)] })
        }
      }
    }
    .padding(.vertical, 8)
  }
}
