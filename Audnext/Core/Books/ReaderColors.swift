import Foundation

enum ReaderAccent: String, CaseIterable, Identifiable, Sendable {
  case system, forest, ocean, iris, maple
  var id: String { rawValue }
  var title: String {
    switch self {
    case .system: "系统蓝"
    case .forest: "松绿"
    case .ocean: "海蓝"
    case .iris: "紫藤"
    case .maple: "秋枫"
    }
  }
}

enum GlassPattern: String, CaseIterable, Identifiable, Sendable {
  case grid, dots, tide
  var id: String { rawValue }
  var title: String {
    switch self {
    case .grid: "网格"
    case .dots: "点阵"
    case .tide: "波纹"
    }
  }
}

/// Linear luminance is used only for contrast. UIKit receives sRGB values.
struct ReaderRGB: Equatable, Sendable {
  let red: Double
  let green: Double
  let blue: Double

  init(_ red: Double, _ green: Double, _ blue: Double) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  init(_ code: UInt32) {
    self.init(Double(code >> 16 & 255) / 255, Double(code >> 8 & 255) / 255, Double(code & 255) / 255)
  }

  var luminance: Double {
    func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  func contrast(_ other: Self) -> Double {
    let first = luminance
    let second = other.luminance
    return (max(first, second) + 0.05) / (min(first, second) + 0.05)
  }

  func mixing(_ other: Self, amount: Double) -> Self {
    Self(red + (other.red - red) * amount, green + (other.green - green) * amount, blue + (other.blue - blue) * amount)
  }
}

/// Use a weighted hue histogram instead of the average pixel. Opposing
/// colors should not wash out into gray. Mostly neutral covers intentionally
/// fall back to the reader's theme instead of promoting a tiny logo.
struct CoverPalette: Equatable, Sendable {
  let light: ReaderRGB
  let dark: ReaderRGB

  private struct Bucket {
    var score: Double = 0
    var red: Double = 0
    var green: Double = 0
    var blue: Double = 0

    mutating func add(_ r: Double, _ g: Double, _ b: Double, weight: Double) {
      score += weight
      red += r * weight
      green += g * weight
      blue += b * weight
    }
  }

  /// The thumbnail is 24 × 24, premultiplied RGBA in sRGB, never full-size
  /// image data. Alpha and neutral regions are excluded from the hue vote.
  init?(pixels: [UInt8]) {
    guard !pixels.isEmpty, pixels.count <= 4 * 4_096, pixels.count.isMultiple(of: 4) else { return nil }
    let count = 24
    var buckets = [Bucket](repeating: Bucket(), count: count)
    var visible = 0
    var colorful = 0
    for i in stride(from: 0, to: pixels.count, by: 4) {
      let alpha = Double(pixels[i + 3])
      guard alpha >= 128 else { continue }
      visible += 1
      let r = min(1, Double(pixels[i]) / alpha)
      let g = min(1, Double(pixels[i + 1]) / alpha)
      let b = min(1, Double(pixels[i + 2]) / alpha)
      let high = max(r, g, b)
      let delta = high - min(r, g, b)
      guard high >= 0.14, delta >= 0.075, delta / high >= 0.15 else { continue }
      colorful += 1
      let hue: Double
      if high == r {
        hue = (g - b) / delta
      } else if high == g {
        hue = 2 + (b - r) / delta
      } else {
        hue = 4 + (r - g) / delta
      }
      let slot = Int(((hue + 6) * Double(count) / 6).rounded()) % count
      let weight = alpha / 255 * (0.17 + delta) * (0.65 + high * 0.35)
      for offset in -1...1 {
        buckets[(slot + count + offset) % count].add(r, g, b, weight: offset == 0 ? weight : weight * 0.4)
      }
    }
    guard visible * 16 >= pixels.count, colorful * 10 >= visible, let best = buckets.max(by: { $0.score < $1.score }),
      best.score > 0
    else { return nil }
    let r = best.red / best.score
    let g = best.green / best.score
    let b = best.blue / best.score
    let high = max(r, g, b)
    let low = min(r, g, b)
    guard high - low > 0.05 else { return nil }
    // Match the hue but constrain both extremes. Use fixed contrast targets
    // against paper and the dark foreground used for filled controls.
    let primary = ReaderRGB((r - low) / (high - low), (g - low) / (high - low), (b - low) / (high - low))
    let white = ReaderRGB(0xFFFFFF)
    let black = ReaderRGB(0)
    let saturated = primary.mixing(white, amount: min(0.31, max(0.03, low / high * 0.45)))
    var day = saturated.mixing(black, amount: 0.14)
    var night = primary.mixing(white, amount: 0.47)
    let paper = ReaderRGB(0xF7FAF7)
    let ink = ReaderRGB(0x00382F)
    for _ in 0..<24 where day.contrast(paper) < 5.0 { day = day.mixing(black, amount: 0.055) }
    for _ in 0..<24 where night.contrast(ink) < 5.5 { night = night.mixing(white, amount: 0.085) }
    light = day
    dark = night
  }
}
