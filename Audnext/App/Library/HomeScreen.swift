import SwiftUI

struct HomeScreen: View {
  @Environment(ReaderContext.self) private var reader
  @State private var showAnnouncement = false

  private var library: ReaderLibrary { reader.library }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 22) {
        header
        if !reader.online {
          NavigationLink(value: ReaderRoute.downloads) {
            Label("网络已断开，打开本机下载", systemImage: "arrow.down.circle")
            Spacer()
            Image(systemName: "chevron.right")
          }.font(.subheadline.weight(.semibold)).readerCard()
        }
        if let text = reader.rules.announcement?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
          Button {
            showAnnouncement = true
          } label: {
            HStack(spacing: 9) {
              Image(systemName: "megaphone")
              Text(text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              Image(systemName: "chevron.right").font(.caption)
            }
            .font(.subheadline)
            .foregroundStyle(Color.forest)
          }
          .sheet(isPresented: $showAnnouncement) {
            NavigationStack {
              ScrollView {
                Text(text).frame(maxWidth: .infinity, alignment: .leading)
                  .textSelection(.enabled).lineSpacing(7).padding(22)
              }
              .readerPage("站点公告")
              .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { showAnnouncement = false } }
              }
            }
            .presentationDetents([.medium, .large])
          }
        }
        if reader.progress.conflicts > 0 || reader.progress.damaged {
          NavigationLink(value: ReaderRoute.conflicts) {
            Label("有收听记录需要确认", systemImage: "arrow.triangle.2.circlepath")
            Spacer()
            Image(systemName: "chevron.right")
          }
          .font(.subheadline.weight(.medium)).foregroundStyle(Color.rust)
          .readerCard(inset: 14)
        }
        if let lead = library.listening.items.first {
          ResumeFeature(book: lead)
        } else if library.home != nil {
          WelcomeFeature()
        }
        if let error = library.homeError ?? library.listening.problem {
          StatusLine(error) { Task { await library.reloadHome() } }
        }
        if let home = library.home {
          LibraryCounts(counts: home.counts)
          if library.listening.items.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
              SectionTitle("最近在听", route: .continuing)
              ForEach(library.listening.items.dropFirst().prefix(3)) { book in
                ContinuingRow(book: book)
              }
            }
          }
          if !home.recentlyAdded.isEmpty {
            BookRail(
              title: "新书上架",
              books: home.recentlyAdded,
              route: .catalog(
                "浏览书库",
                CatalogFilter(
                  library: library.selectedLibrary,
                  sort: reader.rules.recentItemSort == true ? .recent : .title
                )
              )
            )
          }
          if !home.continueSeries.isEmpty {
            BookRail(title: "接着听系列", books: home.continueSeries)
          }
          if home.counts.readableItems == 0 {
            ContentUnavailableView("暂无可见书目", systemImage: "books.vertical", description: Text("试试切换书库，或向站点管理员确认阅读权限。"))
          }
        } else if library.loadingHome {
          ProgressView().frame(maxWidth: .infinity).padding(.top, 70)
        }
      }
      .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 30)
    }
    .toolbar(.hidden, for: .navigationBar)
    .background(Color.paper.ignoresSafeArea())
    .task(id: library.selectedLibrary) { await library.reloadHome() }
    .refreshable { await reader.refresh() }
  }

  private var header: some View {
    HStack(spacing: 7) {
      Image("CloudMark").resizable().scaledToFit().frame(width: 37).accessibilityHidden(true)
      Text("Audnext").font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(Color.ink)
        .lineLimit(1).minimumScaleFactor(0.8)
      Spacer(minLength: 5)
      LibraryPicker()
      SearchLink()
    }
  }
}

private struct ResumeFeature: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  let book: ContinuingBook

  private var ms: Int64 {
    reader.player.book?.id == book.id ? reader.player.positionMs : book.position.bookMs
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 19) {
      HStack {
        Label("继续收听", systemImage: "waveform").font(.subheadline.bold())
        Spacer()
        NavigationLink(value: ReaderRoute.continuing) {
          HStack(spacing: 4) {
            Text("全部在听"); Image(systemName: "chevron.right").font(.caption2.bold())
          }
          .font(.caption.weight(.medium))
          .frame(minHeight: 30)
        }
      }
      .foregroundStyle(Color(red: 0.69, green: 0.95, blue: 0.86))
      NavigationLink(value: ReaderRoute.book(book.id)) {
        HStack(spacing: 18) {
          BookArtwork(cover: book.preview?.cover, title: book.title, size: 360, radius: 12)
            .frame(width: type.isAccessibilitySize ? 74 : 92, height: type.isAccessibilitySize ? 92 : 113)
            .shadow(color: .black.opacity(0.3), radius: 8, y: 5)
          VStack(alignment: .leading, spacing: 9) {
            Text(book.title).font(.title3.bold()).lineLimit(3).multilineTextAlignment(.leading)
            if let total = book.preview?.durationMs, total > 0 {
              ProgressView(value: ListeningTime.fraction(ms, of: total))
                .tint(Color(red: 0.48, green: 0.91, blue: 0.77))
              Text("还剩 \(ListeningTime.duration(max(0, total - ms)))")
                .font(.caption).foregroundStyle(.white.opacity(0.86))
            } else {
              Text("已听 \(ListeningTime.clock(ms))").font(.caption)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      HStack {
        Text(ListeningTime.clock(ms)).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.86))
        Spacer()
        if reader.rules.webPlayback, book.preview?.playable != false {
          Button {
            reader.play(PlayRequest(book.id, title: book.title))
          } label: {
            Label("接着听", systemImage: "play.fill")
              .font(.subheadline.bold())
              .padding(.horizontal, 20).frame(minHeight: 43)
              .background(.white, in: Capsule())
              .foregroundStyle(Color(red: 0.025, green: 0.24, blue: 0.24))
          }
        } else {
          NavigationLink("查看详情", value: ReaderRoute.book(book.id))
        }
      }
    }
    .foregroundStyle(.white)
    .padding(20)
    .background {
      GeometryReader { geometry in
        Image("Bay").resizable().scaledToFill()
          .frame(width: geometry.size.width, height: geometry.size.height)
          .overlay {
            LinearGradient(
              colors: [
                Color(red: 0.025, green: 0.2, blue: 0.2).opacity(0.92),
                Color(red: 0.02, green: 0.16, blue: 0.21).opacity(0.68),
              ],
              startPoint: .bottomLeading,
              endPoint: .topTrailing
            )
          }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
  }
}

private struct WelcomeFeature: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    Button {
      reader.tab = .discover
    } label: {
      VStack(alignment: .leading, spacing: 15) {
        Text("今天想听什么？").font(.title2.bold())
        HStack(spacing: 7) {
          Text("去发现"); Image(systemName: "arrow.right")
        }
        .font(.subheadline.weight(.semibold))
      }
      .foregroundStyle(.white)
      .padding(24)
      .frame(maxWidth: .infinity, minHeight: 170, alignment: .leading)
      .background {
        GeometryReader { geometry in
          Image("Bay").resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height)
            .overlay {
              LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
            }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 24))
    }.buttonStyle(.plain)
  }
}

private struct LibraryCounts: View {
  @Environment(ReaderContext.self) private var reader
  let counts: LibraryHome.Counts

  var body: some View {
    HStack(spacing: 0) {
      count("书库藏书", counts.readableItems, .catalog("浏览书库", CatalogFilter(library: reader.library.selectedLibrary)))
      Divider()
      count("在听", counts.inProgressItems, .continuing)
      Divider()
      count(
        "已听完",
        counts.completedItems,
        .catalog("已听完", CatalogFilter(library: reader.library.selectedLibrary, listening: .completed))
      )
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, 3)
  }

  private func count(_ label: String, _ number: Int, _ route: ReaderRoute) -> some View {
    NavigationLink(value: route) {
      VStack(spacing: 5) {
        Text(number.formatted()).font(.system(.title2, design: .rounded, weight: .semibold))
          .lineLimit(1).minimumScaleFactor(0.62).foregroundStyle(Color.ink)
        Text(label).font(.caption).foregroundStyle(Color.muted)
      }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

struct BookRail: View {
  let title: String
  let books: [BookSummary]
  var route: ReaderRoute?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitle(title, route: route)
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: 15) {
          ForEach(books) { book in BookTile(book: book).frame(width: 122) }
        }.scrollTargetLayout()
      }
      .scrollIndicators(.hidden)
      .scrollTargetBehavior(.viewAligned)
      .scrollClipDisabled()
    }
  }
}
