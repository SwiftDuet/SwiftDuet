import Foundation

// MARK: - UserSettings + AppKit

extension UserSettings {
    /// The store of the settings on macOS, a domain of the user defaults, or `nil` if they aren't saved on macOS.
    static func platformStore(
        appKit: AppKitUserSettingsConfiguration?,
        win32: Win32UserSettingsConfiguration?,
        linux: LinuxUserSettingsConfiguration?
    ) -> any UserSettingsStore? {
        appKit.flatMap(UserDefaultsStore.init)
    }
}

// MARK: - UserDefaultsStore

/// The user's settings in a domain of macOS's user defaults, each as a value of the property list's own type.
@MainActor
final class UserDefaultsStore: UserSettingsStore {
    /// The user defaults that write the domain.
    private let defaults: UserDefaults

    /// The name of the domain, which reads only its own values, without those of the domains it falls back on.
    private let domain: String

    /// Creates the store of the domain that a configuration names, or returns `nil`, with a programming error, if
    /// `UserDefaults` refuses it.
    ///
    /// The application's bundle identifier as the suite name is a programming error too, because `UserDefaults` doesn't
    /// take it; the standard domain, which it names, is used instead.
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

    /// Reads the values of the domain that are of one of ``UserSetting``'s types.
    func load() -> [String: UserSetting] {
        (defaults.persistentDomain(forName: domain) ?? [:]).compactMapValues(Self.setting)
    }

    /// Writes a value to the domain.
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

    /// Removes a value from the domain.
    func remove(_ key: String) {
        defaults.removeObject(forKey: key)
    }

    /// Removes the given values from the domain, and keeps the others.
    func removeAll(_ keys: [String]) {
        for key in keys {
            defaults.removeObject(forKey: key)
        }
    }

    /// The setting of a value of the domain, or `nil` if it isn't of one of ``UserSetting``'s types.
    ///
    /// Booleans and numbers are all `NSNumber`s, which only Core Foundation tells apart.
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
