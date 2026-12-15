import Dispatch
import Foundation

// MARK: - Secrets

/// The application's secrets, such as the tokens of a login or the keys of an API, kept encrypted by the system for the
/// user: in the keychain on macOS, in the Credential Manager on Windows, and in the Secret Service on Linux.
///
/// The application's secrets are ``Desktop/secrets``, kept under the application's identifier,
/// ``Desktop/applicationID``, which the application gives when it starts, usually from the `AppIdentity` that
/// `sd-cli bundle` writes. Each secret has a key:
///
/// ```swift
/// // When the application starts
/// Desktop.shared.applicationID = AppIdentity.appID
///
/// // After the login
/// try await Desktop.shared.secrets.set(refreshToken, for: "google.refresh-token")
///
/// // When the application starts again
/// if let refreshToken = try await Desktop.shared.secrets.string(for: "google.refresh-token") {
///     session.resume(refreshToken: refreshToken)
/// }
///
/// // After the logout
/// try await Desktop.shared.secrets.remove("google.refresh-token")
/// ```
///
/// The user's settings, ``Desktop/userSettings``, are kept in the clear, in a property list, the registry or a file,
/// which anything that reads the user's files, such as a backup, can read too. The system's store of secrets keeps them
/// encrypted with the user's login instead, and shows them to the user in its own application: Keychain Access, the
/// Credential Manager of the Control Panel, or Seahorse and KWallet. A page never reaches them: it asks the window,
/// through an `@Invocable` method.
///
/// Each call goes to the system's store, and nothing is kept in memory: a secret stays in the application's memory no
/// longer than the caller keeps it, and a change made by another process, such as another instance of the application,
/// is seen at once. The calls never block the main actor: the store is reached on a queue of SwiftDuet's own, one call
/// at a time and in the order of the calls, because the system may have to ask the user first, and waits for the
/// answer. Cancelling the task that waits doesn't interrupt a call that has started.
///
/// The rules are the same on every platform, so that an application tried on one behaves the same on the others. A key
/// is made of lower-case ASCII letters, digits, `.`, `_` and `-`, such as `google.refresh-token`, because Windows
/// doesn't tell upper and lower case apart in the names of its credentials; neither the key nor the application's
/// identifier is secret, since the system's applications show them to the user. A secret has ``maximumSize`` bytes at
/// most, the Credential Manager's limit. Using the secrets without a valid ``Desktop/applicationID``, or with a key
/// that breaks the rule, is a programming error; in release builds, the call then throws
/// ``SecretsError/invalidName(_:)``.
///
/// What the store protects against, and what it doesn't, is the platform's. Each secret is encrypted with the user's
/// login, so a copy of the user's files doesn't reveal it. While the user's session is open, though, every process of
/// the user can read the secrets in the Credential Manager and in an unlocked collection of the Secret Service; on
/// macOS, another application that asks for one makes the system ask the user first.
///
/// On macOS, the secrets are items of the login keychain, the keychain in a file, of the class
/// `kSecClassGenericPassword`, whose `kSecAttrService` is the application's identifier and whose `kSecAttrAccount` is
/// the key. The keychain trusts the application that made an item, by its signature, and asks the user before another
/// one reads it, or the same one after its signature has changed. A build of `swift build`, which the linker signs ad
/// hoc, has a signature of its own, so after each build the system may ask again whether the application can use the
/// item.
///
/// On Windows, the secrets are generic credentials of the user, `CRED_TYPE_GENERIC`, kept on this computer,
/// `CRED_PERSIST_LOCAL_MACHINE`, each named `<application's identifier>/<key>`. The Credential Manager doesn't tell
/// upper and lower case apart, so two identifiers that differ only in case share their secrets there.
///
/// On Linux, the secrets are items of the Secret Service's default collection, usually the login keyring of GNOME
/// Keyring or KWallet, with the attributes `xdg:schema` (`org.swiftduet.Secrets`), `service`, the application's
/// identifier, and `key`. A locked collection is unlocked first, which may ask the user for their password. Without a
/// session bus, a Secret Service on it or a default collection, every call throws ``SecretsError/unavailable(_:)`` with
/// the reason, ``SecretsError/UnavailableReason/noSessionBus``,
/// ``SecretsError/UnavailableReason/noSecretService`` or ``SecretsError/UnavailableReason/noDefaultCollection``.
@MainActor
public final class Secrets {
    /// The largest secret, in bytes, on every platform: 2560, the Credential Manager's limit,
    /// `CRED_MAX_CREDENTIAL_BLOB_SIZE`.
    public nonisolated static let maximumSize = 2560

    /// The name under which the secrets are kept: ``Desktop/applicationID``, read at each call.
    private let service: @MainActor () -> String?

    /// Where the secrets are kept: the platform's store, or another in the tests.
    private let store: any SecretStore

    /// Creates the secrets of a service in a store.
    ///
    /// - Parameters:
    ///   - service: Returns the name under which the secrets are kept, at each call.
    ///   - store: Where the secrets are kept.
    init(service: @escaping @MainActor () -> String?, store: any SecretStore) {
        self.service = service
        self.store = store
    }

    // MARK: Reading

    /// Returns the secret kept under a key, or `nil` if there's none.
    ///
    /// ```swift
    /// if let token = try await Desktop.shared.secrets.data(for: "api.token") {
    ///     request.setValue("Bearer \(String(decoding: token, as: UTF8.self))", forHTTPHeaderField: "Authorization")
    /// }
    /// ```
    ///
    /// On Linux, reading a secret of a locked collection unlocks it first, which may ask the user for their password.
    ///
    /// - Parameter key: The secret's key, of lower-case ASCII letters, digits, `.`, `_` and `-`.
    /// - Returns: The secret's bytes, or `nil` if there's no secret under the key.
    /// - Throws: ``SecretsError/unavailable(_:)`` if the system has no store, ``SecretsError/denied`` if the user
    /// refused, and ``SecretsError/failed(_:)`` if the store failed.
    public func data(for key: String) async throws(SecretsError) -> Data? {
        let service = try check(key)
        let store = store
        return try await Self.perform { () throws(SecretsError) in
            try store.read(service: service, key: key)
        }
    }

    /// Returns the secret kept under a key as text, or `nil` if there's none.
    ///
    /// ```swift
    /// let refreshToken = try await Desktop.shared.secrets.string(for: "google.refresh-token")
    /// ```
    ///
    /// - Parameter key: The secret's key, of lower-case ASCII letters, digits, `.`, `_` and `-`.
    /// - Returns: The secret, read as UTF-8, or `nil` if there's no secret under the key or it isn't UTF-8 text.
    /// - Throws: The errors of ``data(for:)``.
    public func string(for key: String) async throws(SecretsError) -> String? {
        try await data(for: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Returns the keys of the application's secrets, in alphabetical order.
    ///
    /// Only the keys that follow the rule are listed: an item that another program kept under the application's
    /// identifier with another name is left out, and isn't removed by ``removeAll()``.
    ///
    /// - Returns: The keys, in alphabetical order.
    /// - Throws: The errors of ``data(for:)``.
    public func keys() async throws(SecretsError) -> [String] {
        let service = try checkService()
        let store = store
        return try await Self.perform { () throws(SecretsError) in
            try Self.validKeys(of: service, in: store)
        }
    }

    // MARK: Writing

    /// Keeps a secret under a key, in place of the one that was there.
    ///
    /// ```swift
    /// try await Desktop.shared.secrets.set(Data(apiKey.utf8), for: "api.token")
    /// ```
    ///
    /// On Linux, writing to a locked collection unlocks it first, which may ask the user for their password.
    ///
    /// - Parameters:
    ///   - value: The secret, ``maximumSize`` bytes at most.
    ///   - key: The secret's key, of lower-case ASCII letters, digits, `.`, `_` and `-`.
    /// - Throws: ``SecretsError/tooLarge`` if the secret has more than ``maximumSize`` bytes, and the errors of
    ///   ``data(for:)``.
    public func set(_ value: Data, for key: String) async throws(SecretsError) {
        try await set(value, contentType: "application/octet-stream", for: key)
    }

    /// Keeps a secret given as text under a key, in place of the one that was there.
    ///
    /// The text is kept as UTF-8, whose bytes are those that count towards ``maximumSize``.
    ///
    /// ```swift
    /// try await Desktop.shared.secrets.set(refreshToken, for: "google.refresh-token")
    /// ```
    ///
    /// - Parameters:
    ///   - value: The secret, ``maximumSize`` bytes at most in UTF-8.
    ///   - key: The secret's key, of lower-case ASCII letters, digits, `.`, `_` and `-`.
    /// - Throws: The errors of ``set(_:for:)-(Data,_)``.
    public func set(_ value: String, for key: String) async throws(SecretsError) {
        try await set(Data(value.utf8), contentType: "text/plain; charset=utf8", for: key)
    }

    /// Removes the secret kept under a key, if there's one.
    ///
    /// - Parameter key: The secret's key, of lower-case ASCII letters, digits, `.`, `_` and `-`.
    /// - Throws: The errors of ``data(for:)``. A key without a secret isn't an error.
    public func remove(_ key: String) async throws(SecretsError) {
        let service = try check(key)
        let store = store
        try await Self.perform { () throws(SecretsError) in
            try store.delete(service: service, key: key)
        }
    }

    /// Removes every secret of the application, those that ``keys()`` lists.
    ///
    /// - Throws: The errors of ``data(for:)``. The secrets removed before an error stay removed.
    public func removeAll() async throws(SecretsError) {
        let service = try checkService()
        let store = store
        try await Self.perform { () throws(SecretsError) in
            for key in try Self.validKeys(of: service, in: store) {
                try store.delete(service: service, key: key)
            }
        }
    }

    /// Keeps a secret under a key, with the content type that the Secret Service records.
    private func set(_ value: Data, contentType: String, for key: String) async throws(SecretsError) {
        let service = try check(key)
        guard value.count <= Self.maximumSize else {
            throw .tooLarge
        }
        let store = store
        try await Self.perform { () throws(SecretsError) in
            try store.write(value, contentType: contentType, service: service, key: key)
        }
    }

    // MARK: Rules

    /// Whether a name can be a key: lower-case ASCII letters, digits, `.`, `_` and `-`, 255 characters at most, such as
    /// `google.refresh-token`.
    nonisolated static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 255
            && key.unicodeScalars.allSatisfy { ("a" ... "z").contains($0) || ("0" ... "9").contains($0)
                || $0 == "." || $0 == "_" || $0 == "-"
            }
    }

    /// Returns the service, the application's identifier; reports a programming error, and throws, if it's missing or
    /// not in reverse DNS.
    private func checkService() throws(SecretsError) -> String {
        guard let service = service(), ApplicationIdentifier.isValid(service) else {
            let reason = service().map { "\"\($0)\" isn't an identifier in reverse DNS" } ?? "it's nil"
            let message = "Desktop.shared.secrets was used, but Desktop.shared.applicationID can't name the "
                + "application's secrets: \(reason)"
            programmingError(message)
            throw .invalidName(message)
        }
        return service
    }

    /// Returns the service; reports a programming error, and throws, if it or a key breaks the rules.
    private func check(_ key: String) throws(SecretsError) -> String {
        let service = try checkService()
        guard Self.isValidKey(key) else {
            let message = "The secret's key \"\(key)\" isn't made of lower-case ASCII letters, digits, \".\", \"_\" "
                + "and \"-\""
            programmingError(message)
            throw .invalidName(message)
        }
        return service
    }

    /// The keys that follow the rule of a service's secrets in a store, in alphabetical order.
    private nonisolated static func validKeys(
        of service: String,
        in store: any SecretStore
    ) throws(SecretsError) -> [String] {
        try Set(store.keys(service: service).filter(isValidKey)).sorted()
    }

    // MARK: Queue

    /// The queue on which every call reaches the store, one at a time, in order.
    private nonisolated static let queue = DispatchQueue(label: "org.swiftduet.Secrets")

    /// Runs `work` on the secrets' queue, and returns what it returns, without blocking the main actor. A failure of
    /// the store is written to SwiftDuet's log too.
    private nonisolated static func perform<Value: Sendable>(
        _ work: @escaping @Sendable () throws(SecretsError) -> Value
    ) async throws(SecretsError) -> Value {
        let outcome: Result<Value, SecretsError> = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Result { () throws(SecretsError) in try work() })
            }
        }
        if case let .failure(.failed(message)) = outcome {
            SDLogger.swiftDuet.warning("The store of secrets failed: \(message)")
        }
        return try outcome.get()
    }
}

// MARK: - SecretStore

/// Where secrets are kept. Each port provides its own, through `Secrets.platformStore()`, which ``Secrets`` uses on its
/// queue only, one call at a time; the tests use one in memory.
protocol SecretStore: Sendable {
    /// Returns the secret of a service kept under a key, or `nil` if there's none.
    func read(service: String, key: String) throws(SecretsError) -> Data?

    /// Keeps the secret of a service under a key, in place of the one that was there.
    ///
    /// - Parameter contentType: The secret's MIME type, which the Secret Service records.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError)

    /// Removes the secret of a service kept under a key, if there's one.
    func delete(service: String, key: String) throws(SecretsError)

    /// Returns the keys of every secret of a service, whatever their names.
    func keys(service: String) throws(SecretsError) -> [String]
}

// MARK: - CredentialName

/// The names of the Credential Manager's credentials that keep the secrets on Windows: `<service>/<key>`.
///
/// It's on every platform, so that the tests run everywhere.
enum CredentialName {
    /// The name of the credential of a service and a key, such as `org.example.Editor/google.refresh-token`.
    static func target(service: String, key: String) -> String {
        "\(service)/\(key)"
    }

    /// The filter of `CredEnumerateW` that matches the credentials of a service, such as `org.example.Editor/*`.
    static func filter(service: String) -> String {
        "\(service)/*"
    }

    /// The key in the name of a credential of a service, or `nil` if the name isn't one of the service's.
    ///
    /// The Credential Manager doesn't tell upper and lower case apart, so neither does the service's part of the name.
    static func key(in target: String, service: String) -> String? {
        let prefix = "\(service)/"
        guard target.count > prefix.count, target.prefix(prefix.count).lowercased() == prefix.lowercased() else {
            return nil
        }
        return String(target.dropFirst(prefix.count))
    }
}
