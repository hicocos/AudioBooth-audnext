import Foundation
import Security

/// Device registrations survive logout. Only the refresh credential of the
/// active login is stored, and it never migrates to another device or iCloud.
struct KeychainStore: SecureStore {
  private let service = (Bundle.main.bundleIdentifier ?? "com.audnext.reader") + ".site"

  private func query(_ key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key,
      kSecAttrSynchronizable as String: false,
    ]
  }

  func read(_ key: String) throws -> Data? {
    var request = query(key)
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else { throw ReaderError.storage }
    return bytes
  }

  func write(_ data: Data?, for key: String) throws {
    let request = query(key)
    guard let data else {
      let status = SecItemDelete(request as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw ReaderError.storage }
      return
    }
    let values: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(request as CFDictionary, values as CFDictionary)
    if status == errSecSuccess { return }
    guard status == errSecItemNotFound,
      SecItemAdd(request.merging(values) { _, new in new } as CFDictionary, nil) == errSecSuccess
    else { throw ReaderError.storage }
  }
}
