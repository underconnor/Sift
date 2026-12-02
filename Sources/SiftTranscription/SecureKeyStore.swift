import Foundation
import Security

public enum SecureKeyStore {
    // A login Keychain generic password works with a locally built macOS app and
    // does not require a provisioning profile or iCloud keychain entitlements.
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.sift.openai",
         kSecAttrAccount as String: "api-key",
         kSecAttrSynchronizable as String: false]
    }

    public static func save(_ key: String) throws {
        let data = Data(try ProviderHTTP.key(key).utf8)
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Sift OpenAI API Key"
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            }
        }
        try check(status)
    }

    public static func load() throws -> String? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = value as? Data, let key = String(data: data, encoding: .utf8) else { throw ProviderError.key }
        return try ProviderHTTP.key(key)
    }

    public static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "키체인 요청이 실패했습니다 (\(status))."])
        }
    }
}
