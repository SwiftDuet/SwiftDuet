// MARK: - Win32UserSettingsConfiguration

/// Windows user settings location stored in the registry under `HKEY_CURRENT_USER\Software\<company>\<application>`.
///
/// In an MSIX package, Windows keeps the key private to the application, and deletes it when the package is
/// uninstalled.
///
/// Registry value names are case-insensitive, so ``UserSettings`` rejects keys differing only in case across all
/// platforms.
///
/// | ``UserSetting`` | Registry value type |
/// |---|---|
/// | ``UserSetting/bool(_:)`` | `REG_DWORD` (`0` or `1`) |
/// | ``UserSetting/int(_:)`` | `REG_QWORD` |
/// | ``UserSetting/double(_:)`` | `REG_SZ` text representation (e.g. `1.25`, `2.0`, `1e-07`) |
/// | ``UserSetting/string(_:)`` | `REG_SZ` |
/// | ``UserSetting/strings(_:)`` | `REG_MULTI_SZ` |
/// | ``UserSetting/data(_:)`` | `REG_BINARY` |
///
/// Because the Windows Registry lacks a native floating-point type, `Double` values persist as text (`REG_SZ`) and read
/// back as ``UserSetting/string(_:)``—use ``UserSetting/double`` to parse both numeric and text forms seamlessly.
/// Strings truncate at any embedded null character, `REG_DWORD` values outside `0...1` decode as integers,
/// `REG_EXPAND_SZ` values read unexpanded, and unsupported registry types are ignored. ``UserSettings/removeAll()``
/// deletes only recognised values while preserving the key, subkeys, and unrecognised entries.
///
/// ```swift
/// let win32 = Win32UserSettingsConfiguration(company: "Example", application: "Clicker")
/// ```
public struct Win32UserSettingsConfiguration: Sendable, Hashable {
    /// Vendor/company key name under `HKEY_CURRENT_USER\Software` (empty strings or names containing `\` log a
    /// programming error).
    public var company: String

    /// Application subkey name under ``company`` (empty strings or names containing `\` log a programming error).
    public var application: String

    /// Creates a Windows Registry settings configuration at `HKEY_CURRENT_USER\Software\<company>\<application>`.
    ///
    /// - Parameters:
    ///   - company: Vendor/company name under `Software`.
    ///   - application: Application name under `company`.
    public init(company: String, application: String) {
        self.company = company
        self.application = application
    }

    /// Relative registry path beneath `HKEY_CURRENT_USER` (`Software\<company>\<application>`).
    public var keyPath: String {
        #"Software\"# + company + #"\"# + application
    }

    /// Validation error message if the registry key path is invalid, or `nil` if valid.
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
