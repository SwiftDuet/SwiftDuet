@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayerBindings
import WinSDK

extension WindowsTests {
    /// The settings on Windows, in keys of the registry of the tests' own, under `Software\SwiftDuetTests`.
    @MainActor
    @Suite(.serialized)
    struct RegistryTests {
        @Test func everyKindOfValueKeepsItsType() {
            withKey { configuration, _ in
                let values: [String: UserSetting] = [
                    "bool": true,
                    "one": 1,
                    "negative": -7,
                    "double": 2.0,
                    "string": "Olá",
                    "strings": ["a", ""],
                    "none": [],
                    "data": .data(Data([0, 255])),
                    "empty": .data(Data()),
                ]
                let settings = UserSettings(appKit: nil, win32: configuration, linux: nil)
                for (key, value) in values {
                    settings[key] = value
                }
                let read = UserSettings(appKit: nil, win32: configuration, linux: nil)
                #expect(read.allKeys == values.keys.sorted())
                #expect(read["bool"] == .bool(true))
                #expect(read["one"] == .int(1))
                #expect(read["negative"] == .int(-7))
                #expect(read["double"] == .string("2.0"))
                #expect(read["double"]?.double == 2)
                #expect(read["string"] == "Olá")
                #expect(read["strings"] == ["a", ""])
                #expect(read["none"] == .strings([]))
                #expect(read["data"] == .data(Data([0, 255])))
                #expect(read["empty"] == .data(Data()))
            }
        }

        @Test func valuesHaveTheRegistrysTypes() throws {
            try withKey { configuration, key in
                let settings = UserSettings(appKit: nil, win32: configuration, linux: nil)
                settings["bool"] = false
                settings["int"] = 5
                settings["double"] = 1.5
                let values = try key.values()
                #expect(values["bool"] == .dword(0))
                #expect(values["int"] == .qword(5))
                #expect(values["double"] == .string("1.5"))
            }
        }

        @Test func valuesWrittenByOthersAreReadByTheirType() {
            withKey { configuration, key in
                var number: DWORD = 5
                setRaw(key, "dword", type: REG_DWORD, bytes: &number, length: 4)
                var three: [UInt8] = [1, 2, 3]
                setRaw(key, "untyped", type: REG_NONE, bytes: &three, length: 3)
                var expandable = Array("%USERPROFILE%\0".utf16)
                setRaw(key, "expandable", type: REG_EXPAND_SZ, bytes: &expandable, length: expandable.count * 2)
                var unterminated = Array("abc".utf16)
                setRaw(key, "unterminated", type: REG_SZ, bytes: &unterminated, length: unterminated.count * 2)
                var list = Array("a\0b\0".utf16)
                setRaw(key, "list", type: REG_MULTI_SZ, bytes: &list, length: list.count * 2)
                let settings = UserSettings(appKit: nil, win32: configuration, linux: nil)
                #expect(settings["dword"] == .int(5))
                #expect(settings["untyped"] == nil)
                #expect(settings["expandable"] == "%USERPROFILE%")
                #expect(settings["unterminated"] == "abc")
                #expect(settings["list"] == ["a", "b"])
            }
        }

        @Test func removingSettingsKeepsTheOtherValues() throws {
            try withKey { configuration, key in
                var three: [UInt8] = [1, 2, 3]
                setRaw(key, "other", type: REG_NONE, bytes: &three, length: 3)
                let settings = UserSettings(appKit: nil, win32: configuration, linux: nil)
                settings["a"] = 1
                settings["b"] = 2
                settings["a"] = nil
                // Outside #expect, whose closure doesn't take the key's typed errors. The value of another program's,
                // of a type that values() doesn't read, is asked of the system.
                let remaining = try key.values().keys.sorted()
                #expect(remaining == ["b"])
                #expect(hasRaw(key, "other"))
                settings.removeAll()
                let others = try key.values()
                #expect(others.isEmpty)
                #expect(hasRaw(key, "other"))
            }
        }

        @Test func aKeyThatDoesNotExistHasNoSettings() {
            withKey { configuration, _ in
                let settings = UserSettings(appKit: nil, win32: configuration, linux: nil)
                #expect(settings.allKeys.isEmpty)
                settings["gone"] = nil
            }
        }

        // MARK: Support

        /// Calls `body` with a new key of the registry, which is deleted afterwards, with the tests' key if it's empty.
        private func withKey(_ body: (Win32UserSettingsConfiguration, UserRegistryKey) throws -> Void) rethrows {
            let configuration = Win32UserSettingsConfiguration(company: "SwiftDuetTests", application: "\(UUID())")
            defer {
                _ = configuration.keyPath.withCString(encodedAs: UTF16.self) { path in
                    RegDeleteTreeW(currentUser, path)
                }
                // It fails while the key has others, those of tests that run at the same time.
                _ = #"Software\SwiftDuetTests"#.withCString(encodedAs: UTF16.self) { path in
                    RegDeleteKeyW(currentUser, path)
                }
            }
            try body(configuration, UserRegistryKey(path: configuration.keyPath))
        }

        /// Whether a key has a value, of any type, as the system's own function says.
        private func hasRaw(_ key: UserRegistryKey, _ name: String) -> Bool {
            let status = key.path.withCString(encodedAs: UTF16.self) { path in
                name.withCString(encodedAs: UTF16.self) { name in
                    RegGetValueW(currentUser, path, name, DWORD(RRF_RT_ANY), nil, nil, nil)
                }
            }
            return Int(status) == Int(ERROR_SUCCESS)
        }

        /// Sets a value with the system's own function, as another program would.
        private func setRaw(
            _ key: UserRegistryKey,
            _ name: String,
            type: some BinaryInteger,
            bytes: UnsafeRawPointer,
            length: Int
        ) {
            let status = key.path.withCString(encodedAs: UTF16.self) { path in
                name.withCString(encodedAs: UTF16.self) { name in
                    RegSetKeyValueW(currentUser, path, name, DWORD(type), bytes, DWORD(length))
                }
            }
            #expect(Int(status) == Int(ERROR_SUCCESS))
        }
    }
}

/// `HKEY_CURRENT_USER`, whose macro Swift doesn't import: `(HKEY)(ULONG_PTR)(LONG)0x80000001`.
private var currentUser: HKEY? {
    HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
}
