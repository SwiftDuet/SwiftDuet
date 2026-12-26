@testable import SwiftDuet
import CGTK
import Foundation
import Testing

/// Whether the system has `libsecret`, which WebKitGTK brings.
private let hasLibSecret = dlopen("libsecret-1.so.0", RTLD_NOW) != nil

/// The secrets of an application in a Flatpak, kept by the system's `libsecret` in an encrypted file, with a key that
/// the tests give it in the place of the portal's.
///
/// `libsecret` reads where the file is once, from the environment, so the tests share it, one at a time.
@Suite(.serialized, .enabled(if: hasLibSecret))
struct PortalSecretStoreTests {
    /// The directory of the tests' file. The environment is ready once it's read.
    private static let directory: URL = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        PortalSecretStore.prepareEnvironment()
        setenv("SECRET_FILE_TEST_PATH", directory.appendingPathComponent("test.keyring").path, 1)
        setenv("SECRET_FILE_TEST_PASSWORD", "a key only for the tests", 1)
        return directory
    }()

    /// The store.
    private let store = PortalSecretStore()
    /// A service that no other test uses.
    private let service = "org.example.\(UUID().uuidString)"

    /// Prepares the environment before the first use of `libsecret`.
    init() {
        _ = Self.directory
    }

    @Test(arguments: [Data("palavra-passe".utf8), Data([0, 1, 0, 255, 0]), Data(), Data(repeating: 7, count: 2560)])
    func aSecretIsReadAsItWasWritten(value: Data) throws {
        try store.write(value, contentType: "application/octet-stream", service: service, key: "a")
        #expect(try store.read(service: service, key: "a") == value)
    }

    @Test func aSecretIsReplacedListedAndDeleted() throws {
        #expect(try store.read(service: service, key: "a") == nil)
        #expect(try store.keys(service: service) == [])
        for (key, value) in [("a", "1"), ("b", "2"), ("a", "3")] {
            try store.write(Data(value.utf8), contentType: "text/plain", service: service, key: key)
        }
        try store.write(Data("4".utf8), contentType: "text/plain", service: service + ".other", key: "c")
        #expect(try store.keys(service: service).sorted() == ["a", "b"])
        #expect(try store.read(service: service, key: "a") == Data("3".utf8))

        try store.delete(service: service, key: "a")
        #expect(try store.read(service: service, key: "a") == nil)
        #expect(try store.keys(service: service) == ["b"])
        // One that isn't there is no problem.
        try store.delete(service: service, key: "a")
        #expect(try store.read(service: service + ".other", key: "c") == Data("4".utf8))
    }

    @Test func theFileDoesNotShowTheSecret() throws {
        try store.write(Data("unmistakable".utf8), contentType: "text/plain", service: service, key: "visible")
        let files = try FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil)
        #expect(!files.isEmpty)
        for file in files {
            let data = try Data(contentsOf: file)
            #expect(data.range(of: Data("unmistakable".utf8)) == nil)
            #expect(data.range(of: Data(service.utf8)) == nil)
        }
    }
}
