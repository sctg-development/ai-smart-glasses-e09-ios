import Foundation
import Security

// MARK: - Keychain storage for secrets

/// Minimal Keychain wrapper for the AI provider API keys.
///
/// Keys are stored as generic passwords with `kSecAttrAccessibleAfterFirstUnlock`, so they can be read while the
/// app runs in the background (the assistant may be driven by a glasses button press while the phone is locked)
/// but never leave the device (`ThisDeviceOnly`: not included in backups or synced).
enum Keychain {

    private static let service = "org.eu.sctg-development.e09lab"

    /// Stores (or replaces) a string.
    /// - Returns: `true` on success.
    @discardableResult
    static func set(_ value: String, forKey key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return true }                  // an empty value means "delete"
        var attributes = base
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    /// Reads a string, or `nil` if it was never stored.
    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
