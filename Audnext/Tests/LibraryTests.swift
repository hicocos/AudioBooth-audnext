import Foundation
import Testing

@testable import AudnextCore

@Test func sharedBookRoundTripAndEditionCheck() throws {
  let edition = Edition()
  let timeline: Timeline = try Wire.decode(from: Data(edition.layout.utf8))
  let point = timeline.position(at: 75_500)
  let link = BookLink(origin: Fixture.origin, item: edition.item, point: point)
  let text = try #require(link.address?.absoluteString)
  #expect(text == "\(Fixture.origin.value)/app/#/reader/book/\(edition.item)?at_ms=75500&version=\(edition.version)")
  #expect(BookLink("海岸\n" + text)?.point(in: timeline) == point)
  #expect(
    BookLink(text.replacingOccurrences(of: edition.version.description, with: ReaderID().description))?.point(
      in: timeline
    ) == nil
  )
  for bad in [
    text + "&at_ms=45", text + "&key=x", text + "\n" + text,
    text.replacingOccurrences(of: "/app/", with: "/api/"),
    text.replacingOccurrences(of: "https://", with: "https://someone@"),
    text.replacingOccurrences(of: "https://", with: "http://"),
    text.replacingOccurrences(of: "75500", with: "-2"),
  ] {
    #expect(BookLink(bad) == nil)
  }
}
