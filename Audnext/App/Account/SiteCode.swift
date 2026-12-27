@preconcurrency import AVFoundation
import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI
import Vision
import VisionKit

struct SiteCode: View {
  @Environment(\.dismiss) private var dismiss
  let origin: Origin

  var body: some View {
    NavigationStack {
      VStack(spacing: 24) {
        if let image {
          Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 260)
            .padding(25).background(.white, in: RoundedRectangle(cornerRadius: 20))
            .accessibilityLabel("站点二维码")
        }
        Text(origin.value).font(.headline).textSelection(.enabled)
        Text("二维码仅包含站点地址。在其他设备上扫码后，仍需登录。")
          .font(.footnote).foregroundStyle(Color.muted).multilineTextAlignment(.center)
      }.padding(22)
        .readerPage("站点二维码")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
  }

  private var image: UIImage? {
    guard !origin.isLocalHTTP else { return nil }
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(origin.value.utf8)
    generator.correctionLevel = "M"
    guard let output = generator.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
      let bitmap = CIContext().createCGImage(output, from: output.extent)
    else { return nil }
    return UIImage(cgImage: bitmap)
  }
}

struct SiteScanner: View {
  @Environment(\.dismiss) private var dismiss
  @State private var camera = false
  @State private var selection: PhotosPickerItem?
  @State private var problem: String?
  @State private var busy = false
  let fill: (Origin) -> Void

  var body: some View {
    NavigationStack {
      VStack(spacing: 18) {
        if camera {
          CodeCamera { result in
            camera = false
            accept(result)
          }.frame(minHeight: 200, maxHeight: 360).clipShape(RoundedRectangle(cornerRadius: 22))
        } else {
          Image(systemName: "qrcode.viewfinder").font(.system(size: 72)).foregroundStyle(Color.forest).padding(
            .vertical,
            20
          )
        }
        Text("只识别 HTTPS 站点地址。扫码后请核对地址，再选择是否连接。")
          .foregroundStyle(Color.muted).font(.subheadline).multilineTextAlignment(.center)
        if let problem { StatusLine(problem) }
        if busy { ProgressView() }
        if !camera && DataScannerViewController.isSupported {
          Button("使用相机扫码", systemImage: "camera") { Task { await startCamera() } }
            .buttonStyle(PrimaryButtonStyle())
        }
        PhotosPicker(selection: $selection, matching: .images) {
          Label("从照片读取二维码", systemImage: "photo")
        }.buttonStyle(.bordered)
      }
      .padding(22).disabled(busy)
      .readerPage("扫描站点二维码")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
      .task(id: selection) {
        guard let selection else { return }
        busy = true
        camera = false
        defer { busy = false }
        do {
          guard let data = try await selection.loadTransferable(type: Data.self), data.count <= 32 * 1024 * 1024 else {
            throw ReaderError.explanation("请使用 32 MB 以内的图片。")
          }
          let value = try await Self.decode(data)
          if !Task.isCancelled { accept(.success(value)) }
        } catch {
          if !Task.isCancelled { problem = "没有识别到唯一的站点二维码，请尝试其他照片。" }
        }
      }
    }
  }

  private func startCamera() async {
    busy = true
    defer { busy = false }
    let authorized = await AVCaptureDevice.requestAccess(for: .video)
    guard authorized && DataScannerViewController.isAvailable else {
      problem = "相机暂不可用。请从照片读取二维码，或返回手动填写。"
      return
    }
    problem = nil
    camera = true
  }

  private func accept(_ result: Result<String, Error>) {
    do {
      let origin = try Origin.scanned(result.get())
      fill(origin)
      dismiss()
    } catch { problem = ReaderError.message(error) }
  }

  private nonisolated static func decode(_ bytes: Data) async throws -> String {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048,
    ]
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw ReaderError.invalidResponse }
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let matches = request.results?.compactMap(\.payloadStringValue) ?? []
    guard matches.count == 1, let first = matches.first else { throw ReaderError.invalidResponse }
    return first
  }
}

private struct CodeCamera: UIViewControllerRepresentable {
  let result: (Result<String, Error>) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(result) }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      qualityLevel: .balanced,
      recognizesMultipleItems: false,
      isHighFrameRateTrackingEnabled: false,
      isPinchToZoomEnabled: true,
      isGuidanceEnabled: true,
      isHighlightingEnabled: true
    )
    scanner.delegate = context.coordinator
    Task { @MainActor [weak scanner] in
      guard let scanner, scanner.delegate != nil else { return }
      do { try scanner.startScanning() } catch { result(.failure(ReaderError.explanation("无法使用相机，请从照片读取二维码。"))) }
    }
    return scanner
  }
  func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}
  static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
    controller.stopScanning()
    controller.delegate = nil
  }

  @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    private let result: (Result<String, Error>) -> Void
    private var delivered = false
    init(_ result: @escaping (Result<String, Error>) -> Void) { self.result = result }
    func dataScanner(
      _ scanner: DataScannerViewController,
      didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      guard !delivered, case .barcode(let code) = addedItems.first, let value = code.payloadStringValue else { return }
      delivered = true
      scanner.stopScanning()
      result(.success(value))
    }
    func dataScanner(
      _ scanner: DataScannerViewController,
      becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
      guard !delivered else { return }
      delivered = true
      result(.failure(ReaderError.explanation("相机连接中断，请重试或选择照片。")))
    }
  }
}
