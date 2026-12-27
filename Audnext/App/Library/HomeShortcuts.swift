import SwiftUI

private enum Shortcut: String, CaseIterable, Identifiable {
  case favorites, lists, marks, history, listening, downloads, recent, sync, accounts, settings
  var id: String { rawValue }

  var description: (String, String, ReaderRoute?) {
    switch self {
    case .favorites: ("收藏", "heart", nil)
    case .lists: ("书单", "music.note.list", nil)
    case .marks: ("书签", "bookmark", .marks)
    case .history: ("历史", "clock.arrow.circlepath", .localHistory)
    case .listening: ("足迹", "calendar", .listening)
    case .downloads: ("下载", "arrow.down.circle", .downloads)
    case .recent: ("在听", "headphones", .continuing)
    case .sync: ("同步", "arrow.triangle.2.circlepath", .conflicts)
    case .accounts: ("账号", "person.2", .accounts)
    case .settings: ("设置", "gearshape", .preferences)
    }
  }
}

struct HomeShortcuts: View {
  @Environment(ReaderContext.self) private var reader
  @State private var editing = false

  private var entries: [Shortcut] {
    var found = Set<Shortcut>()
    return Array(
      (reader.settings.shortcuts.compactMap(Shortcut.init(rawValue:)) + Shortcut.allCases)
        .filter { found.insert($0).inserted }.prefix(4)
    )
  }

  var body: some View {
    HStack(spacing: 6) {
      ForEach(entries) { entry in
        Group {
          if let route = entry.description.2 {
            NavigationLink(value: route) { icon(entry) }
          } else {
            Button {
              reader.showShelf(entry == .favorites ? .books : .lists)
            } label: {
              icon(entry)
            }
          }
        }
        .buttonStyle(.plain)
        .contextMenu { Button("自定义快捷入口", systemImage: "slider.horizontal.3") { editing = true } }
        .accessibilityAction(named: "自定义快捷入口") { editing = true }
      }
    }.sheet(isPresented: $editing) { ShortcutEditor() }
  }

  private func icon(_ entry: Shortcut) -> some View {
    VStack(spacing: 7) {
      Image(systemName: entry.description.1).font(.system(size: 20, weight: .medium))
        .foregroundStyle(Color.forest).frame(width: 47, height: 47).readerSurface(radius: 24)
      Text(entry.description.0).font(.caption.weight(.medium)).foregroundStyle(Color.ink)
    }
    .frame(maxWidth: .infinity).contentShape(Rectangle())
  }
}

struct ShortcutEditor: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var selected: [Shortcut] = []

  var body: some View {
    NavigationStack {
      List {
        Section("按选择顺序显示 · \(selected.count) / 4") {
          ForEach(Shortcut.allCases) { action in
            Button {
              if selected.contains(action) {
                selected.removeAll { $0 == action }
              } else if selected.count < 4 {
                selected.append(action)
              }
            } label: {
              HStack {
                Label(action.description.0, systemImage: action.description.1)
                Spacer()
                if let index = selected.firstIndex(of: action) {
                  Image(systemName: "\(index+1).circle.fill")
                }
              }
            }.disabled(selected.count >= 4 && !selected.contains(action))
          }
        }
      }
      .readerPage("首页快捷入口")
      .onAppear { selected = reader.settings.shortcuts.compactMap(Shortcut.init(rawValue:)) }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            reader.settings.shortcuts = selected.map(\.rawValue); dismiss()
          }
          .disabled(selected.count != 4)
        }
      }
    }
  }
}
