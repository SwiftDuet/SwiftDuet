@testable import SwiftDuet
import Foundation
import Testing
import WinSDK

/// The registration of the application's document types on Windows, with extensions of the tests' own, which are
/// deleted afterwards.
struct DocumentTypeRegistrationTests {
    /// The identifier of the tests' application.
    private static let applicationID = "org.swiftduet.tests"

    @Test func aNewExtensionOpensWithTheExecutableThatRuns() throws {
        try withExtension { fileExtension, progID throws in
            register(fileExtension)
            #expect(try key(progID).values()[""] == .string("Test Document"))
            #expect(try key(progID + #"\shell\open\command"#).values()[""] == .string(command))
            let values = try key("." + fileExtension).values()
            #expect(values[""] == .string(progID))
            #expect(values["Content Type"] == .string("application/x-swiftduet-test"))
            #expect(try key(".\(fileExtension)\\OpenWithProgids").values()[progID] == .string(""))
        }
    }

    @Test func theDocumentsHaveTheIconOfTheExecutableWithTheNumberGiven() throws {
        try withExtension { fileExtension, progID throws in
            register(fileExtension)
            #expect(try key(progID + #"\DefaultIcon"#).values()[""] == nil)
            register(fileExtension, iconID: 101)
            let executable = Bundle.main.executableURL!.windowsPath
            #expect(try key(progID + #"\DefaultIcon"#).values()[""] == .string(executable + ",-101"))
        }
    }

    @Test func anExtensionOfAnotherApplicationOnlyListsThisOne() throws {
        try withExtension { fileExtension, progID throws in
            try key("." + fileExtension).setValue(.string("Example.Document"), named: "")
            try key("." + fileExtension).setValue(.string("text/plain"), named: "Content Type")
            register(fileExtension)
            let values = try key("." + fileExtension).values()
            #expect(values[""] == .string("Example.Document"))
            #expect(values["Content Type"] == .string("text/plain"))
            #expect(try key(".\(fileExtension)\\OpenWithProgids").values()[progID] == .string(""))
        }
    }

    @Test func theCommandOfAnExecutableThatMovedIsUpdated() throws {
        try withExtension { fileExtension, progID throws in
            let commandKey = key(progID + #"\shell\open\command"#)
            try commandKey.setValue(.string(#""C:\Elsewhere\Old.exe" "%1""#), named: "")
            register(fileExtension)
            #expect(try commandKey.values()[""] == .string(command))
        }
    }

    /// The command that opens a document with the tests' executable.
    private var command: String {
        URLSchemeRegistration.command(executable: Bundle.main.executableURL!.windowsPath)
    }

    /// Registers a type with the extension `fileExtension`, and the icon with the number `iconID`, if any.
    private func register(_ fileExtension: String, iconID: UInt16? = nil) {
        let type = DocumentType(
            "Test Document",
            extensions: [fileExtension],
            mimeType: "application/x-swiftduet-test",
            iconID: iconID
        )
        DocumentTypeRegistration.register([type], applicationID: Self.applicationID)
    }

    /// The user's key of the class at `path`.
    private func key(_ path: String) -> UserRegistryKey {
        UserRegistryKey(path: #"Software\Classes\"# + path)
    }

    /// Runs `body` with an extension of its own and its ProgID, and deletes both afterwards.
    private func withExtension(_ body: (String, String) throws -> Void) rethrows {
        let fileExtension = "sdtest" + UUID().uuidString.prefix(8).lowercased()
        let progID = ProgID.make(applicationID: Self.applicationID, fileExtension: fileExtension)
        defer {
            deleteTree(key("." + fileExtension).path)
            deleteTree(key(progID).path)
        }
        try body(fileExtension, progID)
    }

    /// Deletes the key at `path` under `HKEY_CURRENT_USER`, with those inside it.
    private func deleteTree(_ path: String) {
        // `HKEY_CURRENT_USER`, whose macro Swift doesn't import: `(HKEY)(ULONG_PTR)(LONG)0x80000001`.
        let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
        path.withCString(encodedAs: UTF16.self) { path in
            _ = RegDeleteTreeW(currentUser, path)
            _ = RegDeleteKeyW(currentUser, path)
        }
    }
}
