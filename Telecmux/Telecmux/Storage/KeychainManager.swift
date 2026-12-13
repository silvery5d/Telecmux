import Foundation
import Security

/// Reads and writes raw bytes into the iOS Keychain under a private service
/// namespace. Each Host record holds an opaque `account` string (typically a
/// UUID) that resolves to the private key bytes the SSH layer wants.
///
/// All entries live under one `kSecAttrService` so removing the app cleans
/// up everything. Nothing about the key material leaves the Keychain — the
/// JSON store only sees the account string.
enum KeychainStore {
    static let service = "com.telecmux.ssh-keys"

    enum Failure: LocalizedError {
        case write(OSStatus)
        case read(OSStatus)
        case missing
        case malformed

        var errorDescription: String? {
            switch self {
            case .write(let s):  "Keychain write failed (OSStatus \(s))"
            case .read(let s):   "Keychain read failed (OSStatus \(s))"
            case .missing:       "No key found for that account"
            case .malformed:     "Key data is not valid UTF-8"
            }
        }
    }

    @discardableResult
    static func store(_ bytes: Data, as account: String) throws -> String {
        // Replace in place, so a failed write leaves the old entry alone.
        let values: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let query = baseQuery(account: account)
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.write(status) }
        return account
    }

    static func load(_ account: String) throws -> Data {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw Failure.malformed }
            return data
        case errSecItemNotFound:
            throw Failure.missing
        default:
            throw Failure.read(status)
        }
    }

    static func remove(_ account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    static func contains(_ account: String) -> Bool {
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Query that matches by (service, account) only. Accessibility is set
    /// on write, not in the lookup — putting it here would silently miss
    /// entries written under a different `kSecAttrAccessible` value (e.g.
    /// the SDK default `WhenUnlocked`).
    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Thin compatibility shim so existing call sites that read/write keys keep
/// compiling. New code should call `KeychainStore` directly.
enum KeychainManager {
    static func save(key: String, data: Data) throws {
        try KeychainStore.store(data, as: key)
    }
    static func load(key: String) throws -> Data {
        try KeychainStore.load(key)
    }
    static func delete(key: String) {
        KeychainStore.remove(key)
    }
}
