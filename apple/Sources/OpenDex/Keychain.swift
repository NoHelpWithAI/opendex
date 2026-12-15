import Foundation
import Security

/// API keys live in the login Keychain (generic passwords under one service).
/// The app reads them at launch and pushes them to the host in memory; they are
/// never written to disk by the host.
enum Keychain {
    private static let service = "io.opendex.mac.secrets"

    static func get(_ secret: Secret) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: secret.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Store a value; an empty value deletes the item.
    @discardableResult
    static func set(_ secret: Secret, _ value: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: secret.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Every stored secret, keyed by its host name.
    static func all() -> [String: String] {
        var out: [String: String] = [:]
        for secret in Secret.allCases {
            if let v = get(secret) { out[secret.rawValue] = v }
        }
        return out
    }
}
