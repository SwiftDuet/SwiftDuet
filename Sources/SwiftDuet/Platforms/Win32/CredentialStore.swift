import Foundation
import WindowsLayer

// MARK: - Secrets + Win32

extension Secrets {
    /// The store of the secrets on Windows: the user's generic credentials in the Credential Manager.
    static func platformStore() -> any SecretStore {
        CredentialStore()
    }
}

// MARK: - CredentialStore

/// The store of the secrets on Windows: the user's generic credentials in the Credential Manager, through the layer's
/// `WLReadCredential`, `WLWriteCredential`, `WLDeleteCredential` and `WLListCredentials`.
///
/// Each secret is a credential of the type `CRED_TYPE_GENERIC`, named as ``CredentialName`` says, and kept on this
/// computer for every logon session of the user, `CRED_PERSIST_LOCAL_MACHINE`, but not on the user's other computers.
/// The layer's functions run on the calling thread, the queue of ``Secrets``, never on the windows' thread.
struct CredentialStore: SecretStore {
    /// `HRESULT_FROM_WIN32(ERROR_NOT_FOUND)`: there's no such credential.
    private static let notFound = Int32(bitPattern: 0x8007_0490)
    /// `HRESULT_FROM_WIN32(ERROR_NO_SUCH_LOGON_SESSION)`: the logon session has no credentials, as a network logon's.
    private static let noLogonSession = Int32(bitPattern: 0x8007_0520)

    /// Returns the secret of the credential of a service and a key, or `nil` if there's none.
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

    /// Writes the credential of a service and a key, in place of the one that was there.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        let result = CredentialName.target(service: service, key: key).withUTF16Text { target in
            value.withUnsafeBytes { bytes in
                WLWriteCredential(target, bytes.baseAddress, bytes.count)
            }
        }
        try Self.check(result, of: "CredWriteW")
    }

    /// Removes the credential of a service and a key, if there's one.
    func delete(service: String, key: String) throws(SecretsError) {
        let result = CredentialName.target(service: service, key: key).withUTF16Text { target in
            WLDeleteCredential(target)
        }
        try Self.check(result, of: "CredDeleteW")
    }

    /// Returns the keys in the names of the generic credentials of a service.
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

    /// Throws the error of a result of the layer, if it's a failure.
    ///
    /// - Parameters:
    ///   - result: The result.
    ///   - function: The function of the Credential Manager that the layer called.
    private static func check(_ result: WLResult, of function: String) throws(SecretsError) {
        guard result < 0 else {
            return
        }
        if result == noLogonSession {
            throw .unavailable("the user's logon session has no credentials")
        }
        throw .failed("\(function) failed: \(WindowsError(result: result))")
    }
}

/// Adds the name of a credential that the layer listed to the array at `context`.
private func receiveCredentialName(_ context: UnsafeMutableRawPointer, _ name: UnsafePointer<UInt16>) {
    context.assumingMemoryBound(to: [String].self).pointee.append(String(utf16: name))
}
