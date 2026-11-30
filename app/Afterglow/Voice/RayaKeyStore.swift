import Foundation
import Security

/// The Gemini API key, only in the iOS Keychain (this device only, readable while unlocked), as
/// CredentialStore keeps site passwords. Never in UserDefaults, the log or the repository.
enum RayaKeyStore {
    static var service: String { (Bundle.main.bundleIdentifier ?? "afterglow") + ".raya.gemini" }
    static let account = "gemini-api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Trims what a paste brings along; refuses an empty key or one with spaces inside.
    static func clean(_ key: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, k.count <= 256, !k.contains(where: { $0.isWhitespace }) else { return nil }
        return k
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        guard let key = clean(key) else { return false }
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static var hasKey: Bool { load() != nil }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
