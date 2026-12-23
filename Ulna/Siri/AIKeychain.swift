import Foundation
import Security

/// Stores per-provider API keys in the login Keychain instead of plaintext preferences.
enum AIKeychain {
    private static let service = "dev.ulna.Ulna.ai"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(account: String) -> String? {
        var attrs = query(account)
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(attrs as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(query(account) as CFDictionary)
        guard !trimmed.isEmpty else { return }
        var attrs = query(account)
        attrs[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(attrs as CFDictionary, nil)
    }
}
