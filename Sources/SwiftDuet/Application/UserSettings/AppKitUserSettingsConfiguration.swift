// MARK: - AppKitUserSettingsConfiguration

/// Where macOS keeps the user's settings: a domain of the user defaults, `UserDefaults`.
///
/// Each setting is a value of the domain, of the property list's own type: a Boolean, an integer, a real number, a
/// string, an array of strings or data. The system keeps the domain in a property list,
/// `~/Library/Preferences/<domain>.plist`, or in the application's container if it's sandboxed, and the `defaults`
/// command reads it: `defaults read <domain>`.
///
/// ```swift
/// let appKit = AppKitUserSettingsConfiguration()                                     // the standard domain
/// let suite = AppKitUserSettingsConfiguration(suiteName: "com.example.Clicker.settings")
/// ```
public struct AppKitUserSettingsConfiguration: Sendable, Hashable {
    /// The name of the domain, as `UserDefaults(suiteName:)` takes it, or `nil` for the application's standard domain.
    ///
    /// The standard domain, that of `UserDefaults.standard`, is named after the application's bundle identifier, or
    /// after its executable if it has no bundle, as while it's developed with `swift run`. AppKit and WebKit keep some
    /// of their own values there, such as the directory where an open panel was last, so ``UserSettings/allKeys`` lists
    /// those too and ``UserSettings/removeAll()`` removes them. A domain of the application's own, such as
    /// `com.example.Clicker.settings`, has only its settings.
    ///
    /// An empty name is a programming error, and so are `NSGlobalDomain`, the domain of every application, and the
    /// application's bundle identifier, which `UserDefaults` doesn't take as a suite: `nil` names its domain.
    public var suiteName: String?

    /// Creates a configuration that keeps the settings in a domain of the user defaults.
    ///
    /// - Parameter suiteName: The name of the domain, as `UserDefaults(suiteName:)` takes it, or `nil` for the
    /// application's standard domain.
    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    /// Why the configuration names no domain, or `nil` if it names one.
    var problem: String? {
        switch suiteName {
        case "":
            "The suite name of the user settings on macOS is empty"
        case "NSGlobalDomain":
            "The suite name of the user settings on macOS is NSGlobalDomain, the domain of every application"
        default:
            nil
        }
    }
}
