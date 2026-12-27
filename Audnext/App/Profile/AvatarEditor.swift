import ImageIO
import PhotosUI
import SwiftUI

struct ReaderAvatar: View {
  @Environment(ReaderContext.self) private var reader
  @State private var picture: UIImage?
  let size: CGFloat

  var body: some View {
    let id = reader.library.account?.avatarId
    Group {
      if let picture {
        Image(uiImage: picture).resizable().scaledToFill().clipShape(Circle())
      } else {
        Image("CloudMark").resizable().scaledToFit()
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
    .task(id: id) {
      picture = nil
      guard let id, reader.online, let data = try? await reader.api.avatar(id), !Task.isCancelled else { return }
      picture = UIImage(data: data)
    }
  }
}

struct AvatarEditor: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.dismiss) private var dismiss
  @State private var selection: PhotosPickerItem?
  @State private var image: UIImage?
  @State private var offset = CGSize.zero
  @State private var anchor: CGSize?
  @State private var scale: CGFloat = 1
  @State private var cropped: Data?
  @State private var busy = false
  @State private var loading = false
  @State private var remove = false
  @State private var problem: String?
  @State private var challenge: LoginChallenge?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 22) {
          if let image {
            cropper(image)
            HStack {
              Image(systemName: "minus.magnifyingglass")
              Slider(value: $scale, in: 1...4).accessibilityLabel("放大头像")
                .onChange(of: scale) { offset = clamped(offset, image: image) }
              Image(systemName: "plus.magnifyingglass")
            }
            Button("重置裁剪") {
              offset = .zero; scale = 1
            }
          } else {
            ReaderAvatar(size: 154).padding(.top, 20)
          }
          if let problem { StatusLine(problem) }
          if busy || loading { ProgressView() }
          let pickerLabel = image == nil ? "从照片选择" : "重新选择照片"
          PhotosPicker(selection: $selection, matching: .images) {
            Label(pickerLabel, systemImage: "photo.on.rectangle")
          }.buttonStyle(.bordered)
          Text("拖动照片调整位置，滑动滑块缩放。只会上传裁剪后的 256 × 256 像素头像。")
            .font(.footnote).foregroundStyle(Color.muted)
          if reader.library.account?.avatarId != nil {
            Button("移除站点头像", role: .destructive) { remove = true }
          }
        }.padding(24).frame(maxWidth: 500)
      }
      .disabled(busy || loading)
      .readerPage("更换头像")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { Task { await save() } }.disabled(image == nil || busy || loading || !reader.online)
        }
      }
      .task(id: selection) { await loadPhoto() }
      .sheet(item: $challenge) { value in
        VerificationSheet(challenge: value) { result in
          switch result {
          case .success(let proof): Task { await submit(proof) }
          case .failure(let error): problem = ReaderError.message(error)
          }
        }
      }
      .confirmationDialog("从站点移除当前头像？", isPresented: $remove, titleVisibility: .visible) {
        Button("移除头像", role: .destructive) { Task { await delete() } }
      }
    }
    .interactiveDismissDisabled(busy)
  }

  // Offset is stored in 256px output coordinates. Rotation and small screens
  // can change the preview size without changing the chosen crop.
  private func cropper(_ image: UIImage) -> some View {
    GeometryReader { proxy in
      let ratio = proxy.size.width / 256
      let size = scaled(image)
      ZStack {
        Color.white
        Image(uiImage: image).resizable().frame(width: size.width * ratio, height: size.height * ratio)
          .offset(x: offset.width * ratio, y: offset.height * ratio)
      }
      .frame(width: proxy.size.width, height: proxy.size.width)
      .clipped()
      .overlay {
        ZStack {
          Rectangle().fill(.black.opacity(0.35))
          Circle().blendMode(.destinationOut)
        }.compositingGroup().allowsHitTesting(false)
      }.clipShape(RoundedRectangle(cornerRadius: 18))
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 1).onChanged { drag in
          guard ratio > 0 else { return }
          let start = anchor ?? offset
          anchor = start
          offset = clamped(
            CGSize(
              width: start.width + drag.translation.width / ratio,
              height: start.height + drag.translation.height / ratio
            ),
            image: image
          )
        }.onEnded { _ in anchor = nil }
      )
    }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 312)
  }

  private func scaled(_ image: UIImage) -> CGSize {
    let zoom = 256 * scale / min(image.size.width, image.size.height)
    return CGSize(width: image.size.width * zoom, height: image.size.height * zoom)
  }

  private func clamped(_ point: CGSize, image: UIImage) -> CGSize {
    let size = scaled(image)
    let x = max(0, (size.width - 256) / 2)
    let y = max(0, (size.height - 256) / 2)
    return CGSize(width: min(x, max(-x, point.width)), height: min(y, max(-y, point.height)))
  }

  private func render(_ image: UIImage) throws -> Data {
    let size = scaled(image)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    let output = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format).image { context in
      UIColor.white.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
      image.draw(
        in: CGRect(
          x: (256 - size.width) / 2 + offset.width,
          y: (256 - size.height) / 2 + offset.height,
          width: size.width,
          height: size.height
        )
      )
    }
    for quality: CGFloat in [0.92, 0.82, 0.72, 0.62] {
      if let data = output.jpegData(compressionQuality: quality), data.count <= 131_072 { return data }
    }
    throw ReaderError.explanation("头像无法压缩，请换一张图片重试。")
  }

  private func loadPhoto() async {
    guard let selection else { return }
    loading = true
    problem = nil
    defer { if selection == self.selection { loading = false } }
    do {
      guard let data = try await selection.loadTransferable(type: Data.self), data.count <= 32 * 1024 * 1024,
        let decoded = await Self.thumbnail(data)
      else {
        throw ReaderError.explanation("无法读取这张照片，请选择 32 MB 以内的图片。")
      }
      try Task.checkCancellation()
      offset = .zero
      scale = 1
      image = decoded
      cropped = nil
    } catch { if !Task.isCancelled { problem = ReaderError.message(error) } }
  }

  private nonisolated static func thumbnail(_ data: Data) async -> UIImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1800, kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      min(bitmap.width, bitmap.height) > 0
    else { return nil }
    return UIImage(cgImage: bitmap)
  }

  private func save() async {
    guard let image, !busy else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      cropped = try render(image)
      let rules = try await reader.site.rules()
      if reader.library.account?.administrator == false, let config = rules.geetest, config.scenes.avatar?.after == 0 {
        challenge = try await LoginChallenge(site: reader.site, rules: config, scene: .avatar)
      } else {
        busy = false
        await submit(nil)
      }
    } catch { problem = ReaderError.message(error) }
  }

  private func submit(_ proof: VerificationProof?) async {
    guard let cropped, !busy, reader.active else { return }
    busy = true
    defer { busy = false }
    do {
      let id = try await reader.api.saveAvatar(jpeg: cropped, proof: proof)
      reader.library.account?.avatarId = id
      reader.message = "头像已保存。"
      dismiss()
    } catch {
      if proof == nil, (error as? ReaderError)?.code == "GEETEST_REQUIRED" {
        do {
          guard let config = try await reader.site.rules().geetest, config.scenes.avatar != nil else {
            throw ReaderError.explanation("站点的头像验证规则已更改，请稍后重试。")
          }
          challenge = try await LoginChallenge(site: reader.site, rules: config, scene: .avatar)
        } catch { problem = ReaderError.message(error) }
      } else {
        problem = ReaderError.message(error)
      }
    }
  }

  private func delete() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await reader.api.removeAvatar()
      reader.library.account?.avatarId = nil
      reader.message = "头像已移除。"
      dismiss()
    } catch { problem = ReaderError.message(error) }
  }
}
