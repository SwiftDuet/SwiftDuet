import Foundation

// MARK: - LinuxUserSettingsConfiguration

/// Linux user settings location backed by a JSON file at `$XDG_CONFIG_HOME/<directory>/settings.json` (falling back to
/// `~/.config` when `XDG_CONFIG_HOME` is unset or relative per the XDG Base Directory Specification).
///
/// Settings serialise as native JSON booleans, numbers, strings, or string arrays, with binary data encoded as
/// `{"data": "<base64>"}`. Whole-valued `Double` entries serialise without fractional parts and decode back as
/// ``UserSetting/int(_:)``, which ``UserSetting/double`` handles transparently.
///
/// ```json
/// {
///   "recentProjects" : [
///     "Clicker"
///   ],
///   "showConfirmDialog" : false,
///   "thumbnail" : {
///     "data" : "iVBORw0KGgo="
///   },
///   "zoom" : 1.25
/// }
/// ```
///
/// SwiftDuet owns the entire JSON file: unrecognised fields are skipped with a warning on load and omitted on
/// subsequent writes. Corrupt non-object JSON logs an error and resets to empty. Unreadable existing files (e.g.
/// permission errors) log an error and keep edits in memory without overwriting the file on disk. Symbolic links are
/// preserved by writing through to their link target.
///
/// ```swift
/// let linux = LinuxUserSettingsConfiguration(directory: "clicker")
/// ```
public struct LinuxUserSettingsConfiguration: Sendable, Hashable {
    /// Subdirectory name inside `$XDG_CONFIG_HOME` (such as `"clicker"` or `"com.example.Clicker"`). Empty strings,
    /// `.`, `..`, and names containing `/` log a programming error.
    public var directory: String

    /// Creates a Linux settings configuration storing values at `$XDG_CONFIG_HOME/<directory>/settings.json`.
    ///
    /// - Parameter directory: Application subdirectory name inside the XDG config directory.
    public init(directory: String) {
        self.directory = directory
    }

    /// Validation error message if ``directory`` is invalid, or `nil` if valid.
    var problem: String? {
        if directory.isEmpty || directory == "." || directory == ".." {
            return "The directory of the user settings on Linux is \"\(directory)\""
        }
        if directory.contains("/") {
            return "The directory of the user settings on Linux, \"\(directory)\", has a slash"
        }
        return nil
    }

    /// Resolved settings file URL under `XDG_CONFIG_HOME` (when absolute) or `<home>/.config`.
    func fileURL(environment: [String: String], home: URL) -> URL {
        let configuration = environment["XDG_CONFIG_HOME"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }
        return (configuration ?? home.appendingPathComponent(".config", isDirectory: true))
            .appendingPathComponent(directory, isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }
}
