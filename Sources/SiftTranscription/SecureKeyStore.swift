import Foundation
import Security
import SiftCore

public enum SecureKeyStore {
    // The original login-keychain items may trust a previous ad-hoc build. New items
    // get the ACL of the signed Sift application, never an all-applications ACL.
    private static let current = "api-key.v2"
    private static let legacy = "api-key"
    private static let access = NSLock()

    private static func query(_ provider: CloudProvider, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.sift.\(provider.rawValue)",
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    // SecItem defaults to the file-based login keychain on macOS. Its interaction
    // flag is process-wide. Serialize our brief calls and restore the previous value.
    static func withoutPrompt<T>(_ operation: () throws -> T) throws -> T {
        access.lock()
        defer { access.unlock() }
        return try silently(operation)
    }

    private static func silently<T>(_ operation: () throws -> T) throws -> T {
        var previous = DarwinBoolean(true)
        try check(SecKeychainGetUserInteractionAllowed(&previous))
        try check(SecKeychainSetUserInteractionAllowed(false))
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return try operation()
    }

    /// Called by an explicit Settings action only.
    public static func save(_ key: String, provider: CloudProvider = .openAI) throws {
        let data = Data(try ProviderHTTP.key(key).utf8)
        access.lock()
        defer { access.unlock() }
        try store(data, provider: provider)
    }

    private static func store(_ data: Data, provider: CloudProvider) throws {
        let attributes = query(provider, account: current)
        var item = attributes
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Sift \(provider.displayName) API Key"
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try repairAccessIfNeeded(provider)
            try check(SecItemUpdate(attributes as CFDictionary, [kSecValueData as String: data] as CFDictionary))
        } else { try check(status) }
        guard let saved = try silently({ try read(provider, account: current) }), Data(saved.utf8) == data else {
            throw KeyAccessError.needsConnection
        }
    }

    // An update preserves the old ACL. Repair only on a user-initiated Settings action.
    // The default trusted list is the calling application alone. Keep the item in place.
    private static func repairAccessIfNeeded(_ provider: CloudProvider) throws {
        do {
            _ = try silently { try read(provider, account: current) }
        } catch KeyAccessError.needsConnection {
            var item = query(provider, account: current)
            item[kSecReturnRef as String] = true
            var result: CFTypeRef?
            try check(SecItemCopyMatching(item as CFDictionary, &result))
            guard let result, CFGetTypeID(result) == SecKeychainItemGetTypeID() else {
                throw KeyAccessError.needsConnection
            }
            var policy: SecAccess?
            try check(SecAccessCreate("Sift \(provider.displayName) API Key" as CFString, nil, &policy))
            guard let policy else { throw KeyAccessError.needsConnection }
            try check(SecKeychainItemSetAccess(result as! SecKeychainItem, policy))
        }
    }

    private static func read(_ provider: CloudProvider, account: String) throws -> String? {
        var item = query(provider, account: account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = value as? Data, let key = String(data: data, encoding: .utf8) else { throw ProviderError.key }
        return try ProviderHTTP.key(key)
    }

    public static func load(provider: CloudProvider = .openAI) throws -> String? {
        try withoutPrompt {
            try read(provider, account: current) ?? read(provider, account: legacy)
        }
    }

    /// An older build may have saved a credential under a different signing identity.
    /// Only this explicit settings action can display the system migration prompt.
    public static func connectPreviousKey(provider: CloudProvider) throws {
        access.lock()
        defer { access.unlock() }
        try repairAccessIfNeeded(provider)
        if try silently({ try read(provider, account: current) }) != nil { return }
        guard let key = try read(provider, account: legacy) else { throw ProviderError.key }
        try store(Data(key.utf8), provider: provider)
    }

    public static func contains(provider: CloudProvider = .openAI) throws -> Bool {
        try withoutPrompt {
            for name in [current, legacy] {
                let status = SecItemCopyMatching(query(provider, account: name) as CFDictionary, nil)
                if status == errSecSuccess { return true }
                if status != errSecItemNotFound { try check(status) }
            }
            return false
        }
    }

    public static func delete(provider: CloudProvider = .openAI) throws {
        access.lock()
        defer { access.unlock() }
        // Remove the fallback first, so deleting the current item cannot restore an old key.
        for name in [legacy, current] {
            let status = SecItemDelete(query(provider, account: name) as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecInteractionNotAllowed, status != errSecAuthFailed,
              status != errSecUserCanceled else { throw KeyAccessError.needsConnection }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "키체인 요청이 실패했습니다 (\(status))."])
        }
    }
}

public enum KeyAccessError: LocalizedError {
    case needsConnection
    public var errorDescription: String? {
        "저장된 키를 사용할 수 없습니다. 설정의 API 연결 및 사용량에서 기존 키를 연결하거나 키를 다시 저장해 주세요."
    }
}
