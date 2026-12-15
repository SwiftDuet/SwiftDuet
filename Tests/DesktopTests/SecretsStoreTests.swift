@testable import SwiftDuet
import Foundation
import Testing

/// The secrets in the platform's store: the login keychain on macOS, the Credential Manager on Windows, and the Secret
/// Service on Linux, which need the user's session, and on Linux a Secret Service on the session bus.
///
/// The secrets are those of a service of the tests' own, which each test removes first, and leaves none of when it
/// passes.
@MainActor
@Suite(.serialized)
struct SecretsStoreTests {
    /// The secrets of the tests.
    let secrets = Secrets(service: { "org.swiftduet.SecretsTests" }, store: Secrets.platformStore())

    /// A secret written is read back, replaces the one that was there, is listed, and is removed.
    @Test func roundTrip() async throws {
        try await secrets.removeAll()

        #expect(try await secrets.data(for: "token") == nil)
        try await secrets.set("first", for: "token")
        #expect(try await secrets.string(for: "token") == "first")
        try await secrets.set("sécond", for: "token")
        #expect(try await secrets.string(for: "token") == "sécond")

        let bytes = Data((0 ..< Secrets.maximumSize).map { UInt8(truncatingIfNeeded: $0) })
        try await secrets.set(bytes, for: "bytes")
        #expect(try await secrets.data(for: "bytes") == bytes)
        #expect(try await secrets.keys() == ["bytes", "token"])

        try await secrets.remove("token")
        try await secrets.remove("token")
        #expect(try await secrets.data(for: "token") == nil)
        #expect(try await secrets.keys() == ["bytes"])

        try await secrets.removeAll()
        #expect(try await secrets.keys() == [])
    }

    /// An empty secret is kept, and read back empty, not as no secret.
    @Test func emptySecret() async throws {
        try await secrets.removeAll()

        try await secrets.set(Data(), for: "empty")
        #expect(try await secrets.data(for: "empty") == Data())
        try await secrets.remove("empty")
        #expect(try await secrets.keys() == [])
    }
}
