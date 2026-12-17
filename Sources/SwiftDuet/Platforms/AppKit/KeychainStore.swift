import Foundation
import Security

// MARK: - Secrets + AppKit

extension Secrets {
    /// Returns the macOS secret store backed by the login keychain.
    static func platformStore() -> any SecretStore {
        KeychainStore()
    }
}

// MARK: - KeychainStore

/// macOS ``SecretStore`` backed by the file-based login keychain via Security framework `SecItem` APIs.
///
/// Omitting `kSecUseDataProtectionKeychain` targets the user's file-based login keychain, which works without a
/// provisioning profile or keychain access group entitlement (unlike the Data Protection keychain under `swift run` or
/// `sd-cli bundle`).
///
/// Operations run on ``Secrets``'s serial queue because Security calls may present an interactive authorisation prompt.
/// Each secret is stored as a `kSecClassGenericPassword` item keyed by `kSecAttrService` (`service`) and
/// `kSecAttrAccount` (`key`). Updates use `SecItemUpdate` when an item already exists so user-granted application ACLs
/// are preserved.
struct KeychainStore: SecretStore {
    /// Returns the stored secret data for `service` and `key`, or `nil` if none exists.
    func read(service: String, key: String) throws(SecretsError) -> Data? {
        var query = Self.query(service: service, key: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw .failed("SecItemCopyMatching returned no data")
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw Self.error(status, of: "SecItemCopyMatching")
        }
    }

    /// Updates the secret data for `service` and `key`, or inserts a new item if none exists.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        let query = Self.query(service: service, key: key)
        let change = [kSecValueData as String: value] as CFDictionary
        var status = SecItemUpdate(query as CFDictionary, change)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = value
            status = SecItemAdd(item as CFDictionary, nil)
            // Retry as an update if another process inserted the item concurrently.
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, change)
            }
        }
        guard status == errSecSuccess else {
            throw Self.error(status, of: "SecItemUpdate or SecItemAdd")
        }
    }

    /// Deletes any keychain item matching `service` and `key`.
    func delete(service: String, key: String) throws(SecretsError) {
        let status = SecItemDelete(Self.query(service: service, key: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.error(status, of: "SecItemDelete")
        }
    }

    /// Returns all account keys stored for `service` by reading item attributes without decrypting payloads.
    func keys(service: String) throws(SecretsError) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            let items = result as? [[String: Any]] ?? []
            return items.compactMap { $0[kSecAttrAccount as String] as? String }
        case errSecItemNotFound:
            return []
        default:
            throw Self.error(status, of: "SecItemCopyMatching")
        }
    }

    /// Base keychain lookup dictionary for `service` and `key`.
    private static func query(service: String, key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    /// Maps a non-success Security `OSStatus` to a ``SecretsError``.
    ///
    /// - Parameters:
    ///   - status: Non-success Security status code.
    ///   - function: Security function name included in unexpected error messages.
    private static func error(_ status: OSStatus, of function: String) -> SecretsError {
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            return .denied
        case errSecInteractionNotAllowed:
            return .unavailable(.lockedKeychain)
        case errSecNotAvailable, errSecNoSuchKeychain, errSecNoDefaultKeychain:
            return .unavailable(.noKeychain)
        default:
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "error"
            return .failed("\(function) returned \(status): \(message)")
        }
    }
}
