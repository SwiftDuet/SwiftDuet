// MARK: - AppKitUserSettingsConfiguration

/// macOS user settings location backed by a `UserDefaults` domain.
///
/// Stores property list values (`Bool`, `Int`, `Double`, `String`, `[String]`, `Data`) in
/// `~/Library/Preferences/<domain>.plist` (or inside the app's sandbox container), inspectable with
/// `defaults read <domain>`.
///
/// ```swift
/// let appKit = AppKitUserSettingsConfiguration()                                     // standard app domain
/// let suite = AppKitUserSettingsConfiguration(suiteName: "com.example.Clicker.settings")
/// ```
public struct AppKitUserSettingsConfiguration: Sendable, Hashable {
    /// `UserDefaults` suite name, or `nil` to use the standard application domain.
    ///
    /// Note that `UserDefaults.standard` (named after the bundle identifier or executable name) is also used by AppKit
    /// and WebKit for internal keys (such as open panel directories), which will appear in ``UserSettings/allKeys`` and
    /// be removed by ``UserSettings/removeAll()``. Specify a dedicated suite name such as
    /// `com.example.Clicker.settings` to keep app settings isolated.
    ///
    /// Passing an empty string, `"NSGlobalDomain"`, or the application's own bundle identifier (rejected by
    /// `UserDefaults(suiteName:)`) logs a programming error; pass `nil` for the standard domain.
    public var suiteName: String?

    /// Creates a `UserDefaults`-backed settings configuration.
    ///
    /// - Parameter suiteName: `UserDefaults` suite name, or `nil` for the standard application domain.
    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    /// Validation error message if ``suiteName`` is invalid, or `nil` if valid.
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
