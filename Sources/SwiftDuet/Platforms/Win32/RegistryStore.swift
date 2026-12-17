import Foundation

// MARK: - UserSettings + Win32

extension UserSettings {
    /// Returns the Windows Registry settings store under `HKEY_CURRENT_USER`, or `nil` if `win32` is `nil`.
    static func platformStore(
        appKit: AppKitUserSettingsConfiguration?,
        win32: Win32UserSettingsConfiguration?,
        linux: LinuxUserSettingsConfiguration?
    ) -> any UserSettingsStore? {
        win32.map { RegistryStore(key: UserRegistryKey(path: $0.keyPath)) }
    }
}

// MARK: - RegistryStore

/// Stores user settings as values in a Windows Registry key according to ``Win32UserSettingsConfiguration``.
@MainActor
final class RegistryStore: UserSettingsStore {
    /// Registry key holding the settings.
    private let key: UserRegistryKey

    /// Creates a store backed by `key` (which need not exist yet).
    init(key: UserRegistryKey) {
        self.key = key
    }

    /// Reads all recognised settings from the registry key, logging an error and returning `[:]` on failure.
    func load() -> [String: UserSetting] {
        do {
            return try key.values().compactMapValues(Self.setting)
        }
        catch {
            SDLogger.swiftDuet.error("The user settings can't be read from HKEY_CURRENT_USER\\\(key.path): \(error)")
            return [:]
        }
    }

    /// Writes `value` for `name` in the registry key.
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

    /// Deletes the registry value for `name`.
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

    /// Deletes the registry values for `names` while leaving other values and the key itself intact.
    func removeAll(_ names: [String]) {
        for name in names {
            remove(name)
        }
    }

    // MARK: Types

    /// Converts a registry value into a ``UserSetting``, or returns `nil` if unsupported.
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

    /// Converts a ``UserSetting`` into its registry value representation.
    static func registryValue(_ setting: UserSetting) -> UserRegistryKey.Value {
        switch setting {
        case let .bool(value):
            .dword(value ? 1 : 0)
        case let .int(value):
            .qword(UInt64(bitPattern: Int64(value)))
        case let .double(value):
            // Swift's `Double.description` guarantees round-trip exactness without locale formatting.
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
