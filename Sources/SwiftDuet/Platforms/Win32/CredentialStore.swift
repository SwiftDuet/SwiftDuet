import Foundation
import WindowsLayer

// MARK: - Secrets + Win32

extension Secrets {
    /// Returns the Windows Credential Manager secret store.
    static func platformStore() -> any SecretStore {
        CredentialStore()
    }
}

// MARK: - CredentialStore

/// Windows Credential Manager secret store backed by `WLReadCredential`, `WLWriteCredential`, `WLDeleteCredential`, and
/// `WLListCredentials`.
///
/// Secrets are stored as generic credentials (`CRED_TYPE_GENERIC`) named via ``CredentialName`` with local-machine
/// persistence (`CRED_PERSIST_LOCAL_MACHINE`), making them accessible across logon sessions for the user on this
/// computer without roaming. Calls execute directly on ``Secrets``'s serial queue rather than the windows thread.
struct CredentialStore: SecretStore {
    /// `HRESULT_FROM_WIN32(ERROR_NOT_FOUND)`: credential does not exist.
    private static let notFound = Int32(bitPattern: 0x8007_0490)
    /// `HRESULT_FROM_WIN32(ERROR_NO_SUCH_LOGON_SESSION)`: the current logon session has no credential store (for
    /// example, certain network logons).
    private static let noLogonSession = Int32(bitPattern: 0x8007_0520)

    /// Reads the secret stored for `service` and `key`, or returns `nil` if absent.
    func read(service: String, key: String) throws(SecretsError) -> Data? {
        var bytes = [UInt8](repeating: 0, count: Int(WL_CREDENTIAL_MAX_SIZE))
        var length = 0
        let result = CredentialName.target(service: service, key: key).withUTF16Text { target in
            WLReadCredential(target, &bytes, &length)
        }
        if result == Self.notFound {
            return nil
        }
        try Self.check(result, of: "CredReadW")
        return Data(bytes.prefix(length))
    }

    /// Writes or replaces the credential for `service` and `key`.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        let result = CredentialName.target(service: service, key: key).withUTF16Text { target in
            value.withUnsafeBytes { bytes in
                WLWriteCredential(target, bytes.baseAddress, bytes.count)
            }
        }
        try Self.check(result, of: "CredWriteW")
    }

    /// Deletes the credential for `service` and `key` if it exists.
    func delete(service: String, key: String) throws(SecretsError) {
        let result = CredentialName.target(service: service, key: key).withUTF16Text { target in
            WLDeleteCredential(target)
        }
        try Self.check(result, of: "CredDeleteW")
    }

    /// Returns all stored keys belonging to `service`.
    func keys(service: String) throws(SecretsError) -> [String] {
        var names: [String] = []
        let result = CredentialName.filter(service: service).withUTF16Text { filter in
            withUnsafeMutablePointer(to: &names) { names in
                WLListCredentials(filter, receiveCredentialName, names)
            }
        }
        try Self.check(result, of: "CredEnumerateW")
        return names.compactMap { CredentialName.key(in: $0, service: service) }
    }

    /// Throws an appropriate ``SecretsError`` if `result` indicates failure.
    ///
    /// - Parameters:
    ///   - result: WindowsLayer `WLResult` code.
    ///   - function: Credential Manager API name included in error messages.
    private static func check(_ result: WLResult, of function: String) throws(SecretsError) {
        guard result < 0 else {
            return
        }
        if result == noLogonSession {
            throw .unavailable(.noLogonSession)
        }
        throw .failed("\(function) failed: \(WindowsError(result: result))")
    }
}

/// C callback appending an enumerated credential target name to the `[String]` pointer in `context`.
private func receiveCredentialName(_ context: UnsafeMutableRawPointer, _ name: UnsafePointer<UInt16>) {
    context.assumingMemoryBound(to: [String].self).pointee.append(String(utf16: name))
}
