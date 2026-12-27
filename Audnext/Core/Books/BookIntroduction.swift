import Foundation

extension BookDetail {
  static func cleanIntroduction(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let cleaned =
      raw
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\\r\\n", with: "\n")
      .replacingOccurrences(of: "\\n", with: "\n")
      .replacingOccurrences(of: "\u{0060}r\u{0060}n", with: "\n")
      .replacingOccurrences(of: "\u{0060}n", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? nil : cleaned
  }
}
