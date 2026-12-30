import Foundation

/// A radial displacement with zero value and slope at the rim. The maximum
/// strength preserves point ordering, including during the release spring.
struct TouchLens: Sendable {
  let center: CGPoint
  let radius: CGFloat
  let strength: CGFloat
  init(center: CGPoint, radius: CGFloat, strength: CGFloat) {
    self.center = center
    self.radius = max(1, radius)
    self.strength = min(1, max(-0.18, strength))
  }

  func weight(_ point: CGPoint) -> CGFloat {
    guard strength != 0 else { return 0 }
    let x = point.x - center.x
    let y = point.y - center.y
    let distance = (x * x + y * y) / (radius * radius)
    guard distance < 1 else { return 0 }
    let remaining = 1 - distance
    return strength * remaining * remaining
  }

  func displace(_ point: CGPoint) -> CGPoint {
    let magnify = 0.52 * weight(point)
    return CGPoint(x: point.x + (point.x - center.x) * magnify, y: point.y + (point.y - center.y) * magnify)
  }
}
