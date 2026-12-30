import SwiftUI

private struct CoverSpaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }

extension EnvironmentValues {
  var coverSpace: Namespace.ID? {
    get { self[CoverSpaceKey.self] }
    set { self[CoverSpaceKey.self] = newValue }
  }
}

/// Each tile has its own source, including two rails containing the same book.
/// iOS coordinates the interactive pop and rotation with the navigation stack.
struct CoverSource: ViewModifier {
  @Environment(\.coverSpace) private var space
  let id: ReaderID
  let radius: CGFloat

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 18.0, *), let space {
      content.matchedTransitionSource(id: id, in: space) { source in
        source.clipShape(.rect(cornerRadius: radius))
      }
    } else {
      content
    }
  }
}

/// The route captures eligibility when tapped. Rechecking the size class
/// here would recreate an active detail (and restart its work) on rotation.
struct CoverDestination: ViewModifier {
  let id: ReaderID?
  let space: Namespace.ID

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 18.0, *), let id {
      content.navigationTransition(.zoom(sourceID: id, in: space))
    } else {
      content
    }
  }
}

struct AlbumAccent: ViewModifier {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.nightPlayer) private var night
  @Environment(\.readerGlass) private var glass
  let cover: Cover?
  @State private var sampled: Cover?
  @State private var tint: Color?

  private struct Target: Equatable {
    let cover: Cover?
    let online: Bool
  }

  func body(content: Content) -> some View {
    let target = Target(cover: glass && !night && reader.settings.followCover ? cover : nil, online: reader.online)
    let hue = target.cover != nil && sampled == target.cover ? tint : nil
    let accent = night ? Color.bedtime : (hue ?? reader.settings.accent.color)
    content
      .tint(accent).accentColor(accent)
      .task(id: target) {
        guard let cover = target.cover else { tint = nil; sampled = nil; return }
        let value = await reader.covers.tint(cover, size: 480)
        guard !Task.isCancelled else { return }
        sampled = cover
        tint = value
      }
  }
}

/// A brief highlight on the destination only. It does not own the gesture
/// and is removed after the iOS navigation transition has completed.
struct CoverGleam: View {
  @State private var passed = false
  @State private var finished = false

  var body: some View {
    Group {
      if !finished {
        GeometryReader { proxy in
          LinearGradient(colors: [.clear, .white.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: proxy.size.width * 0.45, height: proxy.size.height * 2)
            .rotationEffect(.degrees(18))
            .offset(x: proxy.size.width * (passed ? 1.32 : -0.75), y: -proxy.size.height / 2)
        }
        .clipped()
        .task {
          guard !passed else { return }
          try? await Task.sleep(for: .milliseconds(60))
          guard !Task.isCancelled else { return }
          withAnimation(.easeOut(duration: 0.55)) {
            passed = true
          } completion: {
            finished = true
          }
        }
      }
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}
