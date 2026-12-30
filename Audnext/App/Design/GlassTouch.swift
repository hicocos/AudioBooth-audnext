import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// A single, transient point shared by the visible background and controls.
/// Only those views observe it. The reader, list cells and navigation tree
/// never depend on touch coordinates.
@MainActor @Observable
final class GlassTouch {
  private(set) var point: CGPoint = .zero
  private(set) var down = false
  @ObservationIgnored private var last: TimeInterval = 0

  func moved(_ location: CGPoint, time: TimeInterval) {
    guard !down || time - last >= 1.0 / 45 else { return }
    guard !down || hypot(location.x - point.x, location.y - point.y) >= 1.5 else { return }
    last = time
    point = location
    down = true
  }

  func release() {
    guard down else { return }
    down = false
  }
}

private struct TouchKey: EnvironmentKey {
  static let defaultValue: GlassTouch? = nil
}

extension EnvironmentValues {
  var glassTouch: GlassTouch? {
    get { self[TouchKey.self] }
    set { self[TouchKey.self] = newValue }
  }
}

/// Observes a direct touch without winning a UIKit gesture, delaying scroll
/// recognition or cancelling a control. Never attach to another window.
private final class SurfaceContact: UIGestureRecognizer {
  weak var contact: GlassTouch?
  private weak var finger: UITouch?

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard finger == nil, let touch = touches.first(where: { $0.type == .direct }) else { return }
    finger = touch
    contact?.moved(touch.location(in: view), time: touch.timestamp)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let finger, touches.contains(finger) else { return }
    contact?.moved(finger.location(in: view), time: finger.timestamp)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let finger, touches.contains(finger) else { return }
    finish()
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish() }

  private func finish() {
    finger = nil
    contact?.release()
    state = .failed
  }

  override func reset() {
    super.reset()
    if finger != nil { contact?.release(); finger = nil }
  }
}

struct GlassContactReader: UIViewRepresentable {
  let contact: GlassTouch

  final class Bridge: UIView {
    private let observer = SurfaceContact(target: nil, action: nil)

    func observe(_ contact: GlassTouch) {
      observer.contact = contact
      observer.cancelsTouchesInView = false
      observer.delaysTouchesBegan = false
      observer.delaysTouchesEnded = false
      isUserInteractionEnabled = false
      isAccessibilityElement = false
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if observer.view !== window {
        detach()
        window?.addGestureRecognizer(observer)
      }
    }

    func detach() {
      observer.view?.removeGestureRecognizer(observer)
      observer.contact?.release()
    }
  }

  func makeUIView(context: Context) -> Bridge {
    let bridge = Bridge()
    bridge.observe(contact)
    return bridge
  }

  func updateUIView(_ uiView: Bridge, context: Context) { uiView.observe(contact) }
  static func dismantleUIView(_ uiView: Bridge, coordinator: ()) { uiView.detach() }
}
