import SwiftUI

struct HomeScreen: View {
  @Environment(ReaderContext.self) private var reader
  private var library: ReaderLibrary { reader.library }
  @State private var previewID: ReaderID?

  var body: some View {
    let cards = HomeResume.cards(
      library: library.selectedLibrary,
      player: reader.player,
      recent: library.listening.items
    )
    let featured = cards.first(where: { $0.id == previewID }) ?? cards.first
    let others = library.listening.items.prefix(4).filter { $0.id != featured?.id }.prefix(3)
    let recent = library.home?.recentlyAdded.filter { $0.id != featured?.id } ?? []
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        header
        if !reader.online {
          NavigationLink(value: ReaderRoute.downloads) {
            Label("网络已断开，打开本机下载", systemImage: "arrow.down.circle")
            Spacer()
            Image(systemName: "chevron.right")
          }.font(.subheadline.weight(.semibold)).readerCard()
        }
        if let featured {
          ResumePager(cards: cards, selected: featured, position: $previewID)
        } else if reader.online
          && (library.listening.loading
            || !library.listening.loaded && library.listening.problem == nil && library.homeError == nil)
        {
          PlaceholderFeature()
        } else {
          WelcomeFeature()
        }
        HomeShortcuts()
        if reader.progress.conflicts > 0 || reader.progress.damaged {
          NavigationLink(value: ReaderRoute.conflicts) {
            Label("有收听记录需要确认", systemImage: "arrow.triangle.2.circlepath")
            Spacer()
            Image(systemName: "chevron.right")
          }
          .font(.subheadline.weight(.medium)).foregroundStyle(Color.rust)
          .readerCard(inset: 14)
        }
        if let error = library.homeError ?? library.listening.problem {
          StatusLine(error) { Task { await library.reloadHome(force: true) } }
        }
        if let home = library.home {
          if !recent.isEmpty {
            BookRail(
              title: "最近入库",
              books: recent,
              route: .catalog(
                "浏览书库",
                CatalogFilter(
                  library: library.selectedLibrary,
                  sort: reader.rules.recentItemSort == true ? .recent : .title
                )
              )
            )
          }
          LibraryCounts(counts: home.counts).readerCard(inset: 12)
          if library.isPreview {
            Text(library.loadingHome ? "上次缓存的馆藏 · 正在联网更新" : "上次缓存的馆藏 · 暂未更新").font(.caption).foregroundStyle(
              Color.muted
            )
          }
          if !others.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              SectionTitle("最近在听", route: .continuing)
              ForEach(others) { book in ContinuingRow(book: book) }
            }
          }
          if !home.continueSeries.isEmpty { BookRail(title: "接着听系列", books: home.continueSeries) }
          if home.counts.readableItems == 0 && !library.isPreview {
            ContentUnavailableView(
              "暂无可见书目",
              systemImage: "books.vertical",
              description: Text("试试切换书库，或向站点管理员确认阅读权限。")
            )
          }
        } else if library.loadingHome {
          HStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { _ in
              RoundedRectangle(cornerRadius: 15).fill(Color.muted.opacity(0.1)).aspectRatio(0.9, contentMode: .fit)
            }
          }.accessibilityHidden(true)
        }
      }
      .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 30)
    }
    .toolbar(.hidden, for: .navigationBar)
    .background { ReaderBackdrop() }
    .onChange(of: library.selectedLibrary) { previewID = nil }
    .onChange(of: cards.map(\.id)) { old, next in
      if old.first != next.first || previewID.map({ !next.contains($0) }) == true { previewID = next.first }
    }
    .task(id: library.selectedLibrary) { if reader.online { await library.reloadHome() } }
    .refreshable { await reader.refresh(forceHome: true) }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Image("CloudMark").resizable().scaledToFit().frame(width: 38).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 0) {
        Text("Audnext").font(.system(.title2, design: .rounded, weight: .semibold)).foregroundStyle(Color.forest)
          .lineLimit(1).minimumScaleFactor(0.75)
        if reader.online, !library.libraries.isEmpty, library.librariesError == nil {
          LibraryPicker(compact: true)
        }
      }
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      Spacer(minLength: 2)
      NavigationLink(value: ReaderRoute.downloads) {
        Image(systemName: reader.downloads.active == nil ? "arrow.down.circle" : "arrow.down.circle.fill")
          .frame(width: 44, height: 44).readerSurface(radius: 22)
      }.accessibilityLabel("本机下载")
      NavigationLink(value: ReaderRoute.notifications) {
        Image(systemName: "bell").frame(width: 44, height: 44).readerSurface(radius: 22)
          .overlay(alignment: .topTrailing) { InboxBadge() }
      }.accessibilityLabel("消息中心，\(reader.unread) 条未读" + (reader.hasNewAnnouncement ? "，有新公告" : ""))
      NavigationLink(value: ReaderRoute.search) {
        ViewThatFits(in: .horizontal) {
          Label("找书", systemImage: "magnifyingglass")
            .font(.subheadline.weight(.medium)).fixedSize().padding(.horizontal, 12)
          Image(systemName: "magnifyingglass").frame(width: 44)
        }
        .frame(minHeight: 44).readerSurface(radius: 22)
      }.accessibilityLabel("找书")
    }
    .foregroundStyle(Color.forest)
  }
}

private struct InboxBadge: View {
  @Environment(ReaderContext.self) private var reader
  var body: some View {
    if reader.unread > 0 {
      Text(reader.unread > 99 ? "99+" : String(reader.unread)).font(.caption2.bold())
        .foregroundStyle(.white).padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
        .background(.red, in: Capsule()).offset(x: 3, y: -3)
    } else if reader.hasNewAnnouncement {
      Circle().fill(.red).frame(width: 10, height: 10).padding(3)
    }
  }
}

private struct PlaceholderFeature: View {
  var body: some View {
    HStack(spacing: 16) {
      RoundedRectangle(cornerRadius: 17).fill(Color.muted.opacity(0.12)).frame(width: 106, height: 110)
      VStack(alignment: .leading, spacing: 12) {
        ForEach([0.49, 0.90, 0.76], id: \.self) { width in
          GeometryReader { frame in
            Capsule().fill(Color.muted.opacity(0.12)).frame(width: frame.size.width * width)
          }.frame(height: 12)
        }
        ProgressView().controlSize(.small)
      }.frame(maxWidth: .infinity)
    }.frame(minHeight: 128).readerCard().accessibilityElement(children: .ignore).accessibilityLabel("正在读取上次收听")
  }
}

/// The scroll position belongs to this rail. Only the play button hands a
/// book to the player. Resizing or changing pages cannot trigger playback.
private struct ResumePager: View {
  @Environment(\.readerMotion) private var motion
  @Environment(\.dynamicTypeSize) private var type
  let cards: [HomeResume]
  let selected: HomeResume
  @Binding var position: ReaderID?

  private var page: Int { cards.firstIndex { $0.id == selected.id } ?? 0 }
  // Give every visible page the same height, even if the next cover has a
  // longer title. Avoid reserving a third line when all names are short.
  private var titleLines: Int {
    if type.isAccessibilitySize { return 4 }
    let threshold = type >= .xLarge ? 13 : 16
    return cards.contains { $0.title.prefix(threshold + 1).count > threshold } ? 3 : 2
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        NavigationLink(value: ReaderRoute.continuing) {
          HStack(spacing: 6) {
            Image(systemName: "headphones")
            Text(selected.live ? "当前在听" : "继续收听")
            Image(systemName: "chevron.right").font(.caption2)
          }
          .font(.subheadline.weight(.semibold)).frame(minHeight: 42)
        }.accessibilityHint("查看全部在听书目")
        Spacer(minLength: 4)
        if cards.count > 1 { indicator }
      }.padding(.horizontal, 17)
      if cards.count > 1 {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 0) {
            ForEach(cards) { card in
              ResumeFeature(book: card, titleLines: titleLines)
                .padding(.horizontal, 16)
                .containerRelativeFrame(.horizontal)
                .id(card.id)
            }
          }.scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
      } else {
        ResumeFeature(book: selected, titleLines: nil).padding(.horizontal, 16)
      }
    }
    .padding(.top, 3).padding(.bottom, 16)
    .background {
      LinearGradient(
        colors: [Color.forest.opacity(0.16), Color.forest.opacity(0.07), Color.forest.opacity(0.025)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      ).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
    .readerSurface(radius: 24)
  }

  private var indicator: some View {
    HStack(spacing: 6) {
      if !type.isAccessibilitySize && cards.count <= 7 {
        ForEach(cards) { card in
          Capsule().fill(Color.forest.opacity(card.id == selected.id ? 1 : 0.23))
            .frame(width: card.id == selected.id ? 16 : 6, height: 6)
        }
      } else {
        Text("\(page+1) / \(cards.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
      }
    }
    .animation(motion ? .easeOut(duration: 0.19) : nil, value: selected.id)
    .frame(minWidth: 44, minHeight: 42).contentShape(Rectangle())
    .onTapGesture { setPage((page + 1) % cards.count) }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("续听预览")
    .accessibilityIdentifier("home.preview")
    .accessibilityValue("第 \(page+1) 本，共 \(cards.count) 本")
    .accessibilityAdjustableAction { direction in setPage(page + (direction == .increment ? 1 : -1)) }
  }

  private func setPage(_ index: Int) {
    guard cards.indices.contains(index) else { return }
    withAnimation(motion ? .easeInOut(duration: 0.23) : nil) { position = cards[index].id }
  }
}

private struct ResumeFeature: View {
  @State private var source = ReaderID()
  @Environment(\.coverSpace) private var coverSpace
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dynamicTypeSize) private var type
  let book: HomeResume
  let titleLines: Int?

  private var ms: Int64 {
    let player = reader.player
    guard book.isCurrent(player) else { return book.savedMs ?? 0 }
    if player.awaitingPosition { return player.preparingCard?.positionMs ?? book.savedMs ?? 0 }
    return player.clockMs
  }

  private var action: String {
    if book.live && reader.player.wantsPlayback { return "打开播放器" }
    if let list = book.resumeList { return list.current.selection == nil ? "继续连播" : "继续选集" }
    return "继续收听"
  }

  var body: some View {
    if type.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 14) {
          artwork
          title
        }
        controls
      }
    } else {
      HStack(spacing: 14) {
        artwork
        VStack(alignment: .leading, spacing: 8) {
          title
          controls
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(minHeight: 132)
    }
  }

  private var artwork: some View {
    NavigationLink(value: ReaderRoute.book(book.id, preview: book.preview, source: coverSpace == nil ? nil : source)) {
      BookArtwork(cover: book.cover, title: book.title, size: 360, radius: 16)
        .frame(width: 100, height: 132)
        .shadow(color: Color.black.opacity(0.12), radius: 8, y: 5)
        .modifier(CoverSource(id: source, radius: 16))
    }.buttonStyle(.plain).accessibilityLabel("查看专辑，\(book.title)")
  }

  private var title: some View {
    NavigationLink(
      value: ReaderRoute.book(book.id, preview: book.preview, source: coverSpace == nil ? nil : source)
    ) {
      Text(book.title).font(.title3.bold())
        .lineLimit(titleLines ?? (type.isAccessibilitySize ? 4 : 3), reservesSpace: titleLines != nil)
        .minimumScaleFactor(0.82).multilineTextAlignment(.leading).foregroundStyle(Color.ink)
    }
  }

  @ViewBuilder private var controls: some View {
    if let total = book.duration, total > 0 {
      Text("听至 \(ListeningTime.clock(ms)) · \(ListeningTime.percent(ms, of: total))")
        .font(.caption.monospacedDigit()).foregroundStyle(Color.muted).lineLimit(1).minimumScaleFactor(0.72)
      ProgressView(value: ListeningTime.fraction(ms, of: total))
    } else {
      Text(ListeningTime.clock(ms)).font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
    }
    if reader.rules.webPlayback, book.playable {
      Button {
        if book.isCurrent(reader.player) {
          reader.openPlayer(resumePaused: true)
        } else if let list = book.resumeList,
          reader.online || reader.downloads.localMatch(list.current) != nil
        {
          reader.resumeList(list)
        } else if reader.online {
          reader.play(PlayRequest(book.id, title: book.title), preview: book.preview)
        } else if let copy = reader.downloads.localMatch(
          PlayRequest(book.id, title: book.title, download: book.version)
        ) {
          reader.play(PlayRequest(book.id, title: book.title, download: copy.id), preview: book.preview)
        } else {
          reader.message = "此版本未下载或许可已过期，请联网后重试。"
        }
      } label: {
        Label(action, systemImage: "play.fill").font(
          .subheadline.bold()
        )
        .padding(.horizontal, 15).frame(minHeight: 44)
        .foregroundStyle(Color.onForest).background(Color.forest, in: Capsule())
      }
    } else {
      NavigationLink(
        "查看详情",
        value: ReaderRoute.book(book.id, preview: book.preview, source: coverSpace == nil ? nil : source)
      )
    }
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
      .frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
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
      count("已听完", counts.completedItems, .completedHistory)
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
          ForEach(books) { book in BookTile(book: book).frame(width: 108) }
        }.scrollTargetLayout()
      }
      .scrollIndicators(.hidden)
      .scrollTargetBehavior(.viewAligned)
      .scrollClipDisabled()
    }
  }
}
