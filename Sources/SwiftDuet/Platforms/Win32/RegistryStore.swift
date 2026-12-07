import Foundation
import WindowsLayerBindings

// MARK: - UserSettings + Win32

extension UserSettings {
    /// The store of the settings on Windows, a key of the registry under `HKEY_CURRENT_USER`, or `nil` if they aren't
    /// saved on Windows.
    static func platformStore(
        appKit: AppKitUserSettingsConfiguration?,
        win32: Win32UserSettingsConfiguration?,
        linux: LinuxUserSettingsConfiguration?
    ) -> any UserSettingsStore? {
        win32.map { RegistryStore(key: UserRegistryKey(path: $0.keyPath)) }
    }
}

// MARK: - RegistryStore

/// The user's settings in a key of the registry, each as a value of the type that
/// ``Win32UserSettingsConfiguration`` lists.
@MainActor
final class RegistryStore: UserSettingsStore {
    /// The key.
    private let key: UserRegistryKey

    /// Creates the store of a key, which may not exist yet.
    init(key: UserRegistryKey) {
        self.key = key
    }

    /// Reads the key's values that are settings. A key that can't be read has none, with an error in the log.
    func load() -> [String: UserSetting] {
        do {
            return try key.values().compactMapValues(Self.setting)
        }
        catch {
            SDLogger.swiftDuet.error("The user settings can't be read from HKEY_CURRENT_USER\\\(key.path): \(error)")
            return [:]
        }
    }

    /// Sets the key's value of a setting.
    func write(_ value: UserSetting, for name: String) {
        do {
            try key.setValue(Self.registryValue(value), named: name)
        }
        catch {
            SDLogger.swiftDuet.error(
                "The user setting \"\(name)\" can't be written to HKEY_CURRENT_USER\\\(key.path): \(error)"
            )
        }
    }

    /// Deletes the key's value of a setting.
    func remove(_ name: String) {
        do {
            try key.removeValue(named: name)
        }
        catch {
            SDLogger.swiftDuet.error(
                "The user setting \"\(name)\" can't be removed from HKEY_CURRENT_USER\\\(key.path): \(error)"
            )
        }
    }

    /// Deletes the key's values of the given settings, and keeps the others and the key.
    func removeAll(_ names: [String]) {
        for name in names {
            remove(name)
        }
    }

    // MARK: Types

    /// The setting of a value of the registry, or `nil` if it isn't one.
    static func setting(_ value: UserRegistryKey.Value) -> UserSetting? {
        switch value {
        case let .dword(number):
            number <= 1 ? .bool(number == 1) : .int(Int(number))
        case let .qword(number):
            .int(Int(Int64(bitPattern: number)))
        case let .string(text), let .expandableString(text):
            .string(text)
        case let .multiString(texts):
            .strings(texts)
        case let .binary(bytes):
            .data(bytes)
        }
    }

    /// The value of the registry that keeps a setting.
    static func registryValue(_ setting: UserSetting) -> UserRegistryKey.Value {
        switch setting {
        case let .bool(value):
            .dword(value ? 1 : 0)
        case let .int(value):
            .qword(UInt64(bitPattern: Int64(value)))
        case let .double(value):
            // Swift's text of a `Double` is the shortest that reads back as the same number, and has no locale.
            .string(value.description)
        case let .string(value):
            .string(value)
        case let .strings(value):
            .multiString(value)
        case let .data(value):
            .binary(value)
        }
    }
}
