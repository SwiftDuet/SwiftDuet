@testable import SwiftDuet
import Foundation
import Testing

// MARK: - Rules

/// An application's identifier that a test changes after making the secrets that read it.
@MainActor
private final class Identity {
    /// The identifier, or `nil` before the application gives it.
    var applicationID: String?
}

/// The rules of the secrets' names, the same on every platform, whose breach is a programming error.
@MainActor
struct SecretsRulesTests {
    /// A key is made of lower-case ASCII letters, digits, `.`, `_` and `-`.
    @Test(arguments: ["token", "google.refresh-token", "a_b", "2fa", "-", String(repeating: "a", count: 255)])
    func validKey(_ key: String) {
        #expect(Secrets.isValidKey(key))
    }

    /// An empty key, one with upper-case letters, other characters or more than 255 characters isn't.
    @Test(arguments: ["", "Token", "a/b", "a b", "ação", "a:b", String(repeating: "a", count: 256)])
    func invalidKey(_ key: String) {
        #expect(!Secrets.isValidKey(key))
    }

    /// Without an application's identifier, or with one that isn't in reverse DNS, every call is a programming error,
    /// and throws in release builds, before the store is reached.
    @Test(arguments: [nil, "", "Editor", "org..Editor"] as [String?])
    func invalidApplicationID(_ applicationID: String?) async {
        let store = MemorySecretStore()
        let secrets = Secrets(service: { applicationID }, store: store)
        let recorder = ProgrammingErrorRecorder()
        await ProgrammingErrors.$recorder.withValue(recorder) {
            await #expect(throws: SecretsError.self) { try await secrets.data(for: "token") }
            await #expect(throws: SecretsError.self) { try await secrets.set("x", for: "token") }
            await #expect(throws: SecretsError.self) { try await secrets.remove("token") }
            await #expect(throws: SecretsError.self) { try await secrets.keys() }
            await #expect(throws: SecretsError.self) { try await secrets.removeAll() }
        }
        #expect(recorder.messages.count == 5)
        #expect(recorder.messages.allSatisfy { $0.contains("Desktop.shared.applicationID") })
        #expect(store.calls == 0)
    }

    /// The application's identifier is read at each call, so it can be given after the secrets are made.
    @Test func applicationIDReadAtEachCall() async throws {
        let identity = Identity()
        let secrets = Secrets(service: { identity.applicationID }, store: MemorySecretStore())
        identity.applicationID = "org.example.Editor"
        try await secrets.set("x", for: "token")
        #expect(try await secrets.string(for: "token") == "x")
    }

    /// A key that breaks the rule is a programming error, and throws invalidName in release builds, before the store is
    /// reached.
    @Test func invalidKeyThrows() async {
        let store = MemorySecretStore()
        let secrets = Secrets(service: { "org.example.Editor" }, store: store)
        let recorder = ProgrammingErrorRecorder()
        await ProgrammingErrors.$recorder.withValue(recorder) {
            do {
                try await secrets.set("x", for: "Token")
                Issue.record("A key with an upper-case letter was taken")
            }
            catch {
                guard case SecretsError.invalidName? = error as? SecretsError else {
                    Issue.record("Threw \(error) instead of invalidName")
                    return
                }
            }
        }
        #expect(recorder.messages.count == 1)
        #expect(store.calls == 0)
    }
}

// MARK: - Secrets

/// What the calls do with a store, over one in memory.
@MainActor
struct SecretsTests {
    /// A secret written is read back, as bytes and as text, and replaces the one that was there.
    @Test func roundTrip() async throws {
        let secrets = Secrets(service: { "org.example.Editor" }, store: MemorySecretStore())
        #expect(try await secrets.data(for: "token") == nil)
        try await secrets.set("first", for: "token")
        try await secrets.set("sécond", for: "token")
        #expect(try await secrets.string(for: "token") == "sécond")
        #expect(try await secrets.data(for: "token") == Data("sécond".utf8))
        try await secrets.set(Data([0, 1, 2, 255]), for: "bytes")
        #expect(try await secrets.data(for: "bytes") == Data([0, 1, 2, 255]))
    }

    /// Bytes that aren't UTF-8 read as no text.
    @Test func stringOfBytesThatArentText() async throws {
        let secrets = Secrets(service: { "org.example.Editor" }, store: MemorySecretStore())
        try await secrets.set(Data([0xFF, 0xFE]), for: "bytes")
        #expect(try await secrets.string(for: "bytes") == nil)
    }

    /// Text is kept with a content type of its own, which the Secret Service records.
    @Test func contentTypes() async throws {
        let store = MemorySecretStore()
        let secrets = Secrets(service: { "org.example.Editor" }, store: store)
        try await secrets.set("text", for: "text")
        try await secrets.set(Data([1]), for: "bytes")
        #expect(store.contentTypes["org.example.Editor", default: [:]]["text"] == "text/plain; charset=utf8")
        #expect(store.contentTypes["org.example.Editor", default: [:]]["bytes"] == "application/octet-stream")
    }

    /// A secret of the maximum size is kept, and one byte more is refused before the store is reached.
    @Test func maximumSize() async throws {
        let store = MemorySecretStore()
        let secrets = Secrets(service: { "org.example.Editor" }, store: store)
        try await secrets.set(Data(count: Secrets.maximumSize), for: "largest")
        let calls = store.calls
        await #expect(throws: SecretsError.tooLarge) {
            try await secrets.set(Data(count: Secrets.maximumSize + 1), for: "larger")
        }
        await #expect(throws: SecretsError.tooLarge) {
            try await secrets.set(String(repeating: "é", count: Secrets.maximumSize / 2 + 1), for: "larger")
        }
        #expect(store.calls == calls)
    }

    /// Removing a secret, or one that isn't there, leaves no secret.
    @Test func remove() async throws {
        let secrets = Secrets(service: { "org.example.Editor" }, store: MemorySecretStore())
        try await secrets.set("x", for: "token")
        try await secrets.remove("token")
        try await secrets.remove("token")
        #expect(try await secrets.data(for: "token") == nil)
    }

    /// The keys are those of the service, in alphabetical order, without the names that break the rules; removing them
    /// all leaves the other services' and those names.
    @Test func keysAndRemoveAll() async throws {
        let store = MemorySecretStore()
        let secrets = Secrets(service: { "org.example.Editor" }, store: store)
        let other = Secrets(service: { "org.example.Other" }, store: store)
        try await secrets.set("b", for: "b.token")
        try await secrets.set("a", for: "a.token")
        try await other.set("c", for: "c.token")
        store.insert("Not A Key", service: "org.example.Editor")
        #expect(try await secrets.keys() == ["a.token", "b.token"])

        try await secrets.removeAll()
        #expect(try await secrets.keys() == [])
        #expect(store.keys(of: "org.example.Editor") == ["Not A Key"])
        #expect(try await other.keys() == ["c.token"])
    }

    /// The store's errors reach the caller as they are.
    @Test func storeErrors() async {
        let store = MemorySecretStore()
        store.failure = .unavailable(.noSecretService)
        let secrets = Secrets(service: { "org.example.Editor" }, store: store)
        await #expect(throws: SecretsError.unavailable(.noSecretService)) { try await secrets.data(for: "token") }
        store.failure = .denied
        await #expect(throws: SecretsError.denied) { try await secrets.set("x", for: "token") }
    }

    /// The reasons of an unavailable store are told apart, and each describes itself.
    @Test func unavailableReasons() {
        #expect(SecretsError.unavailable(.noSessionBus) != SecretsError.unavailable(.noSecretService))
        #expect(
            SecretsError.unavailable(.noDefaultCollection).description
                == "the system's store of secrets can't be reached: the Secret Service has no default collection"
        )
        let descriptions = Set(SecretsError.UnavailableReason.allCases.map(\.description))
        #expect(descriptions.count == SecretsError.UnavailableReason.allCases.count)
    }

    /// Calls made one after another reach the store in their order.
    @Test func order() async throws {
        let secrets = Secrets(service: { "org.example.Editor" }, store: MemorySecretStore())
        for index in 0 ..< 50 {
            try await secrets.set("\(index)", for: "counter")
        }
        #expect(try await secrets.string(for: "counter") == "49")
    }
}

// MARK: - Credential names

/// The names of the Credential Manager's credentials, which keep the secrets on Windows.
struct CredentialNameTests {
    /// A credential is named `<service>/<key>`, and the service's are found with `<service>/*`.
    @Test func names() {
        #expect(CredentialName.target(service: "org.example.Editor", key: "token") == "org.example.Editor/token")
        #expect(CredentialName.filter(service: "org.example.Editor") == "org.example.Editor/*")
    }

    /// The key is read from a name of the service, whatever its case, and not from another's.
    @Test func keyInName() {
        #expect(CredentialName.key(in: "org.example.Editor/token", service: "org.example.Editor") == "token")
        #expect(CredentialName.key(in: "ORG.example.editor/token", service: "org.example.Editor") == "token")
        #expect(CredentialName.key(in: "org.example.Editor/", service: "org.example.Editor") == nil)
        #expect(CredentialName.key(in: "org.example.EditorX/token", service: "org.example.Editor") == nil)
        #expect(CredentialName.key(in: "org.example/token", service: "org.example.Editor") == nil)
    }
}

// MARK: - MemorySecretStore

/// A store in memory, which counts its calls and can fail them all with an error.
final class MemorySecretStore: SecretStore, @unchecked Sendable {
    /// The lock of the store's state, which the module's queue and the tests both use.
    private let lock = NSLock()
    /// The secrets, by service and key.
    private var secrets: [String: [String: Data]] = [:]
    /// The content types of the secrets, by service and key.
    private var types: [String: [String: String]] = [:]
    /// How many calls reached the store.
    private var callCount = 0
    /// The error with which every call fails, or `nil`.
    private var error: SecretsError?

    /// How many calls reached the store.
    var calls: Int {
        locked { callCount }
    }

    /// The content types of the secrets, by service and key.
    var contentTypes: [String: [String: String]] {
        locked { types }
    }

    /// The error with which every call fails, or `nil`.
    var failure: SecretsError? {
        get { locked { error } }
        set { locked { error = newValue } }
    }

    /// Keeps a secret under a name, whatever it is, as another program could.
    func insert(_ key: String, service: String) {
        locked { secrets[service, default: [:]][key] = Data() }
    }

    /// The keys of a service's secrets, in alphabetical order.
    func keys(of service: String) -> [String] {
        locked { secrets[service, default: [:]].keys.sorted() }
    }

    /// Runs `body` while holding the lock, which `NSLock.withLock` does only from macOS 14.
    private func locked<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Counts a call, and throws the error if there's one.
    private func call() throws(SecretsError) {
        let error = locked {
            callCount += 1
            return self.error
        }
        if let error {
            throw error
        }
    }

    /// Returns a secret.
    func read(service: String, key: String) throws(SecretsError) -> Data? {
        try call()
        return locked { secrets[service]?[key] }
    }

    /// Keeps a secret.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        try call()
        locked {
            secrets[service, default: [:]][key] = value
            types[service, default: [:]][key] = contentType
        }
    }

    /// Removes a secret.
    func delete(service: String, key: String) throws(SecretsError) {
        try call()
        locked { _ = secrets[service]?.removeValue(forKey: key) }
    }

    /// Returns the keys of a service's secrets.
    func keys(service: String) throws(SecretsError) -> [String] {
        try call()
        return locked { Array(secrets[service, default: [:]].keys) }
    }
}
