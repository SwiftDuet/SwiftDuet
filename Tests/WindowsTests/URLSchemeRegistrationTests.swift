@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayerBindings
import WinSDK

/// The registration of the application's URL schemes on Windows, with schemes of the tests' own, which are deleted
/// afterwards.
struct URLSchemeRegistrationTests {
    @Test func theCommandPassesTheURLToTheExecutableInQuotes() {
        #expect(
            URLSchemeRegistration.command(executable: #"C:\Program Files\Example\Example.exe"#)
                == #""C:\Program Files\Example\Example.exe" "%1""#
        )
    }

    @Test func aSchemeIsAURLProtocolOpenedByTheExecutableThatRuns() throws {
        try withScheme { scheme, key, commandKey in
            URLSchemeRegistration.register([scheme])
            let values = try key.values()
            #expect(values[""] == .string("URL:\(scheme)"))
            #expect(values["URL Protocol"] == .string(""))
            #expect(try commandKey.values()[""] == .string(command))
        }
    }

    @Test func aSchemeRegisteredForAnotherExecutableIsTakenOver() throws {
        try withScheme { scheme, key, commandKey in
            try key.setValue(.string("URL:\(scheme)"), named: "")
            try key.setValue(.string(""), named: "URL Protocol")
            try commandKey.setValue(.string(#""C:\Elsewhere\Old.exe" "%1""#), named: "")
            URLSchemeRegistration.register([scheme])
            #expect(try commandKey.values()[""] == .string(command))
        }
    }

    @Test func aSchemeAlreadyRegisteredIsLeftAsItIs() throws {
        try withScheme { scheme, key, commandKey in
            try key.setValue(.string("Example's links"), named: "")
            try key.setValue(.string(""), named: "URL Protocol")
            try commandKey.setValue(.string(command), named: "")
            URLSchemeRegistration.register([scheme])
            #expect(try key.values()[""] == .string("Example's links"))
        }
    }

    @Test func everySchemeIsRegistered() throws {
        try withScheme { first, _, firstCommand throws in
            try withScheme { second, _, secondCommand throws in
                URLSchemeRegistration.register([first, second])
                #expect(try firstCommand.values()[""] == .string(command))
                #expect(try secondCommand.values()[""] == .string(command))
            }
        }
    }

    /// The command that opens the URLs of the schemes with the tests' executable.
    private var command: String {
        URLSchemeRegistration.command(executable: Bundle.main.executableURL!.windowsPath)
    }

    /// Runs `body` with a scheme of its own, its key and the key of its command, and deletes the scheme afterwards.
    private func withScheme(
        _ body: (String, UserRegistryKey, UserRegistryKey) throws -> Void
    ) rethrows {
        let scheme = "swiftduettests-\(UUID().uuidString.lowercased())"
        let path = #"Software\Classes\"# + scheme
        defer {
            _ = path.withCString(encodedAs: UTF16.self) { path in
                RegDeleteTreeW(currentUser, path)
            }
            _ = path.withCString(encodedAs: UTF16.self) { path in
                RegDeleteKeyW(currentUser, path)
            }
        }
        try body(scheme, UserRegistryKey(path: path), UserRegistryKey(path: path + #"\shell\open\command"#))
    }
}

/// `HKEY_CURRENT_USER`, whose macro Swift doesn't import: `(HKEY)(ULONG_PTR)(LONG)0x80000001`.
private var currentUser: HKEY? {
    HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
}
