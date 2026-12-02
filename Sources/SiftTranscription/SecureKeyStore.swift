import Foundation
import Security
import SiftCore

public enum SecureKeyStore {
    // A login Keychain generic password works with a locally built macOS app and
    // does not require a provisioning profile or iCloud keychain entitlements.
    private static func query(_ provider: CloudProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.sift.\(provider.rawValue)",
         kSecAttrAccount as String: "api-key",
         kSecAttrSynchronizable as String: false]
    }

    public static func save(_ key: String, provider: CloudProvider = .openAI) throws {
        let query = query(provider)
        let data = Data(try ProviderHTTP.key(key).utf8)
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Sift \(provider.displayName) API Key"
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            }
        }
        try check(status)
    }

    public static func load(provider: CloudProvider = .openAI) throws -> String? {
        var item = query(provider)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = value as? Data, let key = String(data: data, encoding: .utf8) else { throw ProviderError.key }
        return try ProviderHTTP.key(key)
    }

    public static func contains(provider: CloudProvider = .openAI) throws -> Bool {
        let status = SecItemCopyMatching(query(provider) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    public static func delete(provider: CloudProvider = .openAI) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "키체인 요청이 실패했습니다 (\(status))."])
        }
    }
}
