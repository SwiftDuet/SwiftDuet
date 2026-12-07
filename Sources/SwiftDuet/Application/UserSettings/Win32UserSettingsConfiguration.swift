// MARK: - Win32UserSettingsConfiguration

/// Where Windows keeps the user's settings: a key of the registry,
/// `HKEY_CURRENT_USER\Software\<company>\<application>`.
///
/// Each setting is a value of the key, named after the setting's key. The registry's names don't tell upper and lower
/// case apart, so ``UserSettings`` doesn't take a key that differs only in case from another, on any platform.
///
/// | ``UserSetting`` | Registry |
/// |---|---|
/// | ``UserSetting/bool(_:)`` | `REG_DWORD`, 0 or 1 |
/// | ``UserSetting/int(_:)`` | `REG_QWORD` |
/// | ``UserSetting/double(_:)`` | `REG_SZ`, the number's text, as Swift writes it: `1.25`, `2.0`, `1e-07` |
/// | ``UserSetting/string(_:)`` | `REG_SZ` |
/// | ``UserSetting/strings(_:)`` | `REG_MULTI_SZ` |
/// | ``UserSetting/data(_:)`` | `REG_BINARY` |
///
/// The registry has no type for floating-point numbers, so a `Double` is kept as a text, as other programs keep them,
/// and reads back as a ``UserSetting/string(_:)``: read it with ``UserSetting/double``, which reads numbers from texts
/// too. A text ends at its first zero character, if it has one, as the registry's other readers take it. A value
/// written by someone else is read by its type: a `REG_DWORD` other than 0 or 1 as an integer, a `REG_EXPAND_SZ` as a
/// text whose variables aren't expanded, and the other types not at all. ``UserSettings/removeAll()`` removes the
/// values it read, and keeps the key, its subkeys and the values of other types.
///
/// ```swift
/// let win32 = Win32UserSettingsConfiguration(company: "Example", application: "Clicker")
/// ```
public struct Win32UserSettingsConfiguration: Sendable, Hashable {
    /// The name of the company, or of the developer, under which the application keeps its settings.
    ///
    /// An empty name is a programming error, and so is one with a backslash, which would name another key.
    public var company: String

    /// The name of the application.
    ///
    /// An empty name is a programming error, and so is one with a backslash, which would name another key.
    public var application: String

    /// Creates a configuration that keeps the settings in the key `HKEY_CURRENT_USER\Software\<company>\<application>`.
    ///
    /// - Parameters:
    ///   - company: The name of the company, or of the developer, under which the application keeps its settings.
    ///   - application: The name of the application.
    public init(company: String, application: String) {
        self.company = company
        self.application = application
    }

    /// The path of the key, under `HKEY_CURRENT_USER`: `Software\<company>\<application>`.
    public var keyPath: String {
        #"Software\"# + company + #"\"# + application
    }

    /// Why the configuration names no key, or `nil` if it names one.
    var problem: String? {
        for (name, value) in [("company", company), ("application", application)] {
            if value.isEmpty {
                return "The \(name) of the user settings on Windows is empty"
            }
            if value.contains(#"\"#) {
                return "The \(name) of the user settings on Windows, \"\(value)\", has a backslash"
            }
        }
        return nil
    }
}
