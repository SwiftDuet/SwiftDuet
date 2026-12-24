@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayer
import WinSDK

/// The registration that Windows needs to show the application's notifications, with an application of the tests' own,
/// which is deleted afterwards.
struct ToastRegistrationTests {
    @Test func theRegistrationNamesTheApplicationAndItsExecutable() throws {
        let registration = ToastRegistration(applicationID: "org.swiftduet.tests-\(UUID().uuidString.lowercased())")
        defer {
            Self.deleteTree(registration.applicationKey.path)
            Self.deleteTree(#"Software\Classes\CLSID\"# + registration.activatorID)
        }
        #expect(!registration.exists)
        try registration.write()
        #expect(registration.exists)
        #expect(try registration.applicationKey.values()["DisplayName"] == .string(PlatformApplication.name))
        #expect(try registration.applicationKey.values()["CustomActivator"] == .string(registration.activatorID))
        let executable = Bundle.main.executableURL!.windowsPath
        #expect(try registration.commandKey.values()[""] == .string("\"\(executable)\" -ToastActivated"))
    }

    /// Outside an MSIX package, as the tests run, the application registers itself.
    @Test func theTestsAreNotInAPackage() {
        #expect(!WLIsPackaged())
    }

    /// Deletes the key at `path` under `HKEY_CURRENT_USER`, with those inside it.
    private static func deleteTree(_ path: String) {
        // `HKEY_CURRENT_USER`, whose macro Swift doesn't import: `(HKEY)(ULONG_PTR)(LONG)0x80000001`.
        let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
        path.withCString(encodedAs: UTF16.self) { path in
            _ = RegDeleteTreeW(currentUser, path)
            _ = RegDeleteKeyW(currentUser, path)
        }
    }
}
