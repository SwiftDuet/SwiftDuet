import Foundation
import Security

// MARK: - Secrets + AppKit

extension Secrets {
    /// The store of the secrets on macOS: the login keychain.
    static func platformStore() -> any SecretStore {
        KeychainStore()
    }
}

// MARK: - KeychainStore

/// The store of the secrets on macOS: the keychain, through the `SecItem` functions.
///
/// Without `kSecUseDataProtectionKeychain`, the functions reach the keychain in a file, the user's login keychain,
/// which any program of the user's can use. The data protection keychain would need the entitlement of a keychain's
/// access group, which only a provisioning profile authorises, and neither `swift run` nor `sd-cli bundle` gives one.
///
/// Its functions may be called on any thread, and are called on the queue of ``Secrets``, because the keychain may ask
/// the user, and waits for the answer.
///
/// Each secret is an item of the class `kSecClassGenericPassword`, whose `kSecAttrService` is the service and whose
/// `kSecAttrAccount` is the key. A secret is changed with `SecItemUpdate`, so that the item keeps the applications
/// that the user allowed, and added with `SecItemAdd` only when there's none.
struct KeychainStore: SecretStore {
    /// Returns the data of the item of a service and a key, or `nil` if there's none.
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

    /// Changes the data of the item of a service and a key, or adds the item if there's none.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        let query = Self.query(service: service, key: key)
        let change = [kSecValueData as String: value] as CFDictionary
        var status = SecItemUpdate(query as CFDictionary, change)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = value
            status = SecItemAdd(item as CFDictionary, nil)
            // Another process added the item in the meantime: change it.
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, change)
            }
        }
        guard status == errSecSuccess else {
            throw Self.error(status, of: "SecItemUpdate or SecItemAdd")
        }
    }

    /// Removes the item of a service and a key, if there's one.
    func delete(service: String, key: String) throws(SecretsError) {
        let status = SecItemDelete(Self.query(service: service, key: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.error(status, of: "SecItemDelete")
        }
    }

    /// Returns the accounts of the items of a service, which reading the attributes gives without asking the user.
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

    /// The query of the item of a service and a key.
    private static func query(service: String, key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    /// The error of a status that the keychain returned.
    ///
    /// - Parameters:
    ///   - status: The status, which isn't `errSecSuccess`.
    ///   - function: The function that returned it.
    private static func error(_ status: OSStatus, of function: String) -> SecretsError {
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            return .denied
        case errSecInteractionNotAllowed:
            return .unavailable("the keychain is locked and can't ask the user to unlock it")
        case errSecNotAvailable, errSecNoSuchKeychain, errSecNoDefaultKeychain:
            return .unavailable("the user has no keychain")
        default:
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "error"
            return .failed("\(function) returned \(status): \(message)")
        }
    }
}
