import Foundation
import Security

/// Secrets of one module in the login Keychain, never in the settings plist.
public struct Keychain: Sendable {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    public func value(for account: String) -> String? {
        var query = item(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Nil or empty removes the value.
    @discardableResult
    public func set(_ value: String?, for account: String) -> Bool {
        var item = item(account)
        SecItemDelete(item as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        item[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private func item(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
