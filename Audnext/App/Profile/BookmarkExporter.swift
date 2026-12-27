import SwiftUI
import UniformTypeIdentifiers

private struct NotebookFile: FileDocument {
  static var readableContentTypes: [UTType] { [.plainText] }
  let data: Data
  init(_ data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct BookmarkExporter: View {
  @Environment(ReaderContext.self) private var reader
  let results: BookmarkSearch.Output?
  @State private var selected: BookmarkSearch.Output?
  @State private var exporting = false
  @State private var document: NotebookFile?
  @State private var choosing = false
  @State private var job: Task<Void, Never>?

  var body: some View {
    Button {
      if let results { selected = results }
    } label: {
      if exporting { ProgressView().controlSize(.small) } else { Image(systemName: "square.and.arrow.up") }
    }
    .accessibilityLabel("导出当前筛选的书签")
    .disabled(exporting || choosing || (results?.notes.isEmpty != false && results?.pending.isEmpty != false))
    .confirmationDialog(
      "导出当前结果为文本？",
      isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
      titleVisibility: .visible,
      presenting: selected
    ) { snapshot in
      if !snapshot.notes.isEmpty {
        Button("导出已保存的 \(snapshot.notes.count) 条") { prepare(snapshot, includePending: false) }
      }
      if !snapshot.pending.isEmpty {
        Button(
          snapshot.notes.isEmpty ? "导出待同步的 \(snapshot.pending.count) 条" : "全部导出，含 \(snapshot.pending.count) 条待同步笔记"
        ) {
          prepare(snapshot, includePending: true)
        }
      }
    } message: { _ in
      Text("文本包含书名、章节、时间和明文笔记。请选择可信的保存位置。")
    }
    .fileExporter(
      isPresented: $choosing,
      document: document,
      contentType: .plainText,
      defaultFilename: "Audnext-书签-" + ListeningJournal.key(Date())
    ) { result in
      document = nil
      guard reader.active else { return }
      switch result {
      case .success: reader.message = "书签已保存为文本。"
      case .failure: reader.message = "未能导出书签，请检查保存位置和空间。"
      }
    }
    .onChange(of: choosing) { if !choosing { document = nil } }
    .onDisappear { if !choosing { job?.cancel(); document = nil } }
  }

  private func prepare(_ snapshot: BookmarkSearch.Output, includePending: Bool) {
    guard !exporting && !choosing else { return }
    exporting = true
    job = Task {
      defer { exporting = false; job = nil }
      do {
        let bytes = try await snapshot.notebook(includePending: includePending)
        guard reader.active && !Task.isCancelled else { return }
        document = NotebookFile(bytes)
        choosing = true
      } catch {
        if !Task.isCancelled && reader.active { reader.message = ReaderError.message(error) }
      }
    }
  }
}
