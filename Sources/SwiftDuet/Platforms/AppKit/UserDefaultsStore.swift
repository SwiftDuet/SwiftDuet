import Foundation

// MARK: - UserSettings + AppKit

extension UserSettings {
    /// Returns the macOS settings store backed by `UserDefaults`, or `nil` if unconfigured on macOS.
    static func platformStore(
        appKit: AppKitUserSettingsConfiguration?,
        win32: Win32UserSettingsConfiguration?,
        linux: LinuxUserSettingsConfiguration?
    ) -> any UserSettingsStore? {
        appKit.flatMap(UserDefaultsStore.init)
    }
}

// MARK: - UserDefaultsStore

/// macOS ``UserSettingsStore`` backed by a `UserDefaults` domain, storing values in native property list types.
@MainActor
final class UserDefaultsStore: UserSettingsStore {
    /// Target `UserDefaults` instance.
    private let defaults: UserDefaults

    /// Persistent domain name read without falling back to shared/global defaults domains.
    private let domain: String

    /// Creates a store for the configured `UserDefaults` domain, returning `nil` (after logging a programming error) if
    /// `UserDefaults` rejects the suite name.
    ///
    /// Passing the application's bundle identifier as `suiteName` is also a programming error (falling back to
    /// `.standard`); pass `nil` to target the standard application domain.
    init?(_ configuration: AppKitUserSettingsConfiguration) {
        let standardDomain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        if let suiteName = configuration.suiteName, suiteName == Bundle.main.bundleIdentifier {
            programmingError(
                "The suite name of the user settings, \"\(suiteName)\", is the application's bundle identifier, which "
                    + "UserDefaults doesn't take: give nil for the application's standard domain"
            )
        }
        if let suiteName = configuration.suiteName, suiteName != Bundle.main.bundleIdentifier {
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                programmingError("The user defaults refuse the suite name of the user settings, \"\(suiteName)\"")
                return nil
            }
            self.defaults = defaults
            domain = suiteName
        }
        else {
            defaults = .standard
            domain = standardDomain
        }
    }

    /// Loads all values from the persistent domain that map to ``UserSetting`` cases.
    func load() -> [String: UserSetting] {
        (defaults.persistentDomain(forName: domain) ?? [:]).compactMapValues(Self.setting)
    }

    /// Writes `value` for `key` into the domain.
    func write(_ value: UserSetting, for key: String) {
        switch value {
        case let .bool(value):
            defaults.set(value, forKey: key)
        case let .int(value):
            defaults.set(value, forKey: key)
        case let .double(value):
            defaults.set(value, forKey: key)
        case let .string(value):
            defaults.set(value, forKey: key)
        case let .strings(value):
            defaults.set(value, forKey: key)
        case let .data(value):
            defaults.set(value, forKey: key)
        }
    }

    /// Removes the setting for `key` from the domain.
    func remove(_ key: String) {
        defaults.removeObject(forKey: key)
    }

    /// Removes all settings matching `keys` while leaving other entries intact.
    func removeAll(_ keys: [String]) {
        for key in keys {
            defaults.removeObject(forKey: key)
        }
    }

    /// Converts a property-list value into a ``UserSetting``, or returns `nil` for unsupported types.
    ///
    /// Distinguishes booleans, floats, and integers within `NSNumber` using Core Foundation type IDs.
    static func setting(_ object: Any) -> UserSetting? {
        switch object {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            if CFNumberIsFloatType(number) {
                return .double(number.doubleValue)
            }
            return Int(exactly: number).map(UserSetting.int)
        case let string as String:
            return .string(string)
        case let data as Data:
            return .data(data)
        case let array as [Any]:
            return (array as? [String]).map(UserSetting.strings)
        default:
            return nil
        }
    }
}
