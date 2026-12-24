import Foundation
import Security
import LocalAuthentication

public struct KeychainStore: Sendable {
  private let service: String
  public init(service: String = "app.speakey.credentials") { self.service = service }
  private func query(_ name: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: name,
    ]
  }
  private func check(_ status: OSStatus) throws {
    if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
  }
  public func read(_ name: String) throws -> String? {
    try read(name, interactive: true)
  }
  public func configured(_ name: String) -> Bool {
    guard let value = try? read(name, interactive: false) else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  private func read(_ name: String, interactive: Bool) throws -> String? {
    var q = query(name)
    if !interactive {
      let context = LAContext()
      context.interactionNotAllowed = true
      q[kSecUseAuthenticationContext as String] = context
    }
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let s = SecItemCopyMatching(q as CFDictionary, &item)
    if s == errSecItemNotFound { return nil }
    try check(s)
    guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return value
  }
  public func set(_ name: String, _ value: String) throws {
    let q = query(name)
    let fields = [kSecValueData as String: Data(value.utf8)]
    let s = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
    if s == errSecItemNotFound {
      var new = q
      new[kSecValueData as String] = Data(value.utf8)
      new[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      try check(SecItemAdd(new as CFDictionary, nil))
    } else {
      try check(s)
    }
  }
  public func remove(_ name: String) throws {
    let s = SecItemDelete(query(name) as CFDictionary)
    if s != errSecItemNotFound { try check(s) }
  }
}
