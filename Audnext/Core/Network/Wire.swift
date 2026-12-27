import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import CSHA
#endif

/// Audnext receipts identify canonical sync JSON by digest. UUID's default encoding is uppercase on
/// Apple platforms, while the server serializes IDs in lower case.
struct ReaderID: Hashable, Codable, Sendable, CustomStringConvertible {
  private let value: UUID

  init() { value = UUID() }

  init?(_ string: String) {
    guard let uuid = UUID(uuidString: string) else { return nil }
    value = uuid
  }

  var description: String { value.uuidString.lowercased() }
  var isEmpty: Bool { description == "00000000-0000-0000-0000-000000000000" }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let id = try ReaderID(container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid identifier")
    }
    self = id
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}

enum Wire {
  static func encode<T: Encodable>(_ object: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(object)
  }

  static func decode<T: Decodable>(_ type: T.Type = T.self, from data: Data) throws -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      let value = try container.decode(String.self)
      // On iOS 17 the fractional-seconds option must match the string.
      // Calling .time(...) on the style would select a time-only layout.
      let style = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
      return try Date(value, strategy: style)
    }
    do { return try decoder.decode(type, from: data) } catch { throw ReaderError.invalidResponse }
  }

  static func digest(_ data: Data) -> String {
    #if canImport(CryptoKit)
    let bytes = SHA256.hash(data: data)
    #else
    var bytes = [UInt8](repeating: 0, count: Int(SHA256_DIGEST_LENGTH))
    _ = data.withUnsafeBytes { SHA256($0.bindMemory(to: UInt8.self).baseAddress, data.count, &bytes) }
    #endif
    return bytes.map { String(format: "%02x", $0) }.joined()
  }
}
