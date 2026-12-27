import Foundation

extension BookDetail {
  /// Descriptions may come from HTML or plain text files with escaped line
  /// endings. Keep them as text so embedded images and links never load.
  static func cleanIntroduction(_ raw: String?) -> String? {
    guard var value = raw else { return nil }
    if value.contains("<") {
      value =
        value
        .replacingOccurrences(
          of: #"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>"#,
          with: "",
          options: .regularExpression
        )
        .replacingOccurrences(
          of: #"(?i)<(?:br|hr|/(?:p|div|li|h[1-6]|blockquote|tr))\b[^>]*>"#,
          with: "\n",
          options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)</?[a-z][a-z0-9:-]*(?:\s[^>]*?)?/?>"#, with: "", options: .regularExpression)
    }
    if value.contains("&") { value = decodedEntities(value) }
    let cleaned =
      value
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\\r\\n", with: "\n")
      .replacingOccurrences(of: #"\\n(?![a-zA-Z0-9_])"#, with: "\n", options: .regularExpression)
      .replacingOccurrences(of: "\u{0060}r\u{0060}n", with: "\n")
      .replacingOccurrences(of: "\u{0060}n\u{0060}n", with: "\n\n")
      .replacingOccurrences(of: "\u{0060}n(?![a-zA-Z0-9_\u{0060}])", with: "\n", options: .regularExpression)
      .replacingOccurrences(of: #"\n[ \t]*\n(?:[ \t]*\n)+"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? nil : cleaned
  }

  private static func decodedEntities(_ source: String) -> String {
    guard let entities = try? NSRegularExpression(pattern: #"&(#(?:[xX][\da-fA-F]{1,6}|\d{1,7})|[a-zA-Z]{2,8});"#)
    else { return source }
    let names = [
      "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
      "hellip": "…", "mdash": "—", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
    ]
    let text = source as NSString
    var offset = 0
    var result = ""
    for match in entities.matches(in: source, range: NSRange(location: 0, length: text.length)) {
      let body = text.substring(with: match.range(at: 1))
      let replacement: String
      if let name = names[body] {
        replacement = name
      } else if body.hasPrefix("#") {
        let hex = body.lowercased().hasPrefix("#x")
        guard let code = UInt32(body.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
          let scalar = Unicode.Scalar(code), code >= 32 || code == 10 || code == 13
        else { continue }
        replacement = String(scalar)
      } else {
        continue
      }
      result += text.substring(with: NSRange(location: offset, length: match.range.location - offset))
      result += replacement
      offset = NSMaxRange(match.range)
    }
    return result + text.substring(from: offset)
  }
}
