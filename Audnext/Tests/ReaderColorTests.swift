import Foundation
import Testing

@testable import AudnextCore

private func block(_ pixel: [UInt8], count: Int = 576) -> [UInt8] {
  Array(repeating: pixel, count: count).flatMap { $0 }
}

@Test func grayBlackTransparentOrMalformedArtworkUsesTheTheme() throws {
  for pixel: [UInt8] in [
    [0, 0, 0, 255], [254, 254, 254, 255], [126, 124, 129, 255], [5, 0, 28, 255], [255, 40, 0, 0],
  ] {
    #expect(CoverPalette(pixels: block(pixel)) == nil)
  }
  #expect(CoverPalette(pixels: []) == nil && CoverPalette(pixels: [255, 0, 3]) == nil)
  #expect(CoverPalette(pixels: block([255, 99, 0, 255], count: 4097)) == nil)
  #expect(CoverPalette(pixels: block([0, 0, 0, 255], count: 558) + block([255, 0, 0, 255], count: 18)) == nil)
  #expect(CoverPalette(pixels: block([0, 0, 0, 0], count: 493) + block([10, 255, 0, 255], count: 83)) == nil)
}

@Test func coverHueDoesNotCancelOutAtColorBoundariesOrWithOppositeColors() throws {
  let warm = try #require(
    CoverPalette(
      pixels: block([221, 19, 5, 255], count: 120)
        + block([220, 4, 28, 255], count: 140) + block([3, 160, 170, 255], count: 195)
    )
  )
  #expect(warm.light.red > warm.light.blue * 2 && warm.dark.red > warm.dark.green)
  let cool = try #require(CoverPalette(pixels: block([15, 78, 208, 255])))
  #expect(cool.light.blue > cool.light.red * 2 && cool.dark.blue > cool.dark.red)
  let water = try #require(CoverPalette(pixels: block([0, 128, 128, 128])))
  #expect(water.light.green == water.light.blue && water.dark.blue > water.dark.red)
  #expect(warm != cool && cool != water)
}

@Test func coverColorsKeepButtonAndTextContrastAcrossTheRGBSpectrum() throws {
  var count = 0
  for red in stride(from: 0, through: 255, by: 17) {
    for green in stride(from: 0, through: 255, by: 17) {
      for blue in stride(from: 0, through: 255, by: 17) {
        guard let palette = CoverPalette(pixels: [UInt8(red), UInt8(green), UInt8(blue), 255]) else { continue }
        count += 1
        #expect(palette.light.contrast(ReaderRGB(0xF7FAF7)) >= 5.0)
        #expect(palette.light.contrast(ReaderRGB(0xFFFFFF)) >= 5.0)
        #expect(palette.dark.contrast(ReaderRGB(0x00382F)) >= 5.5)
        #expect(palette.dark.contrast(ReaderRGB(0x0F1917)) >= 5.5)
      }
    }
  }
  #expect(count > 3800)
}

@Test @MainActor func visualPreferencesPreserveBothLegacyColorsAndStayLocalToTheAccount() throws {
  let name = "appearance-\(ReaderID())"
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(true, forKey: "one.blueAccent")
  defaults.set(false, forKey: "two.blueAccent")
  let first = ReaderSettings(scope: "one", store: defaults)
  let second = ReaderSettings(scope: "two", store: defaults)
  #expect(first.accent == .ocean && second.accent == .forest)
  #expect(first.followCover && first.soundLight && !first.trueBlack && first.glassPattern == .grid)
  first.accent = .maple
  first.trueBlack = true
  first.followCover = false
  first.soundLight = false
  first.glassPattern = .dots
  let saved = ReaderSettings(scope: "one", store: defaults)
  #expect(
    saved.accent == .maple && saved.trueBlack && !saved.followCover && !saved.soundLight && saved.glassPattern == .dots
  )
  #expect(second.followCover && !second.trueBlack && second.glassPattern == .grid)
  first.accent = .forest
  #expect(!defaults.bool(forKey: "one.blueAccent"))
}

@Test func touchMagnificationHasNoGapsAtTheRimOrReversedTicksOnRelease() {
  let origin = CGPoint(x: 92, y: 88)
  for strength: CGFloat in [-1, -0.1, 0, 0.5, 1, 2] {
    let lens = TouchLens(center: origin, radius: 90, strength: strength)
    #expect(lens.displace(origin).x == origin.x && lens.displace(origin).y == origin.y)
    var previous: CGFloat = -100
    for offset in -100...100 {
      let point = CGPoint(x: origin.x + CGFloat(offset), y: origin.y)
      let next = lens.displace(point)
      #expect(next.x > previous && next.y == point.y)
      if abs(offset) >= 90 || strength == 0 { #expect(next.x == point.x && next.y == point.y) }
      previous = next.x
    }
  }
}
