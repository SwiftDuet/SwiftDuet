import Foundation

// MARK: - LinuxUserSettingsConfiguration

/// Where Linux keeps the user's settings: a JSON file in the user's configuration directory,
/// `$XDG_CONFIG_HOME/<directory>/settings.json`.
///
/// The configuration directory is the one that the XDG Base Directory Specification names: `$XDG_CONFIG_HOME`, or
/// `~/.config` if that isn't an absolute path. The file is an object whose members are the settings, each with JSON's
/// own value: a Boolean, a number, a string or an array of strings. Bytes, which JSON has no value for, are an object
/// with their Base64 text, `{"data": "…"}`. JSON writes a whole `Double` without a fraction, so it reads back as an
/// ``UserSetting/int(_:)``; ``UserSetting``'s numbers allow for it.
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
/// The file is SwiftDuet's: it's written whole, so a member that isn't a setting is left out when it's read, with a
/// warning in the log, and lost when it's next written. A file that isn't a JSON object is taken for an empty one, with
/// an error in the log. A file that can't be read, such as one the user can't read, isn't written, so that the settings
/// it has aren't lost: the changes stay in memory, with an error in the log. A file that is a symbolic link stays one,
/// and the file it leads to is written.
///
/// ```swift
/// let linux = LinuxUserSettingsConfiguration(directory: "clicker")
/// ```
public struct LinuxUserSettingsConfiguration: Sendable, Hashable {
    /// The name of the application's directory in the user's configuration directory, such as `clicker` or
    /// `com.example.Clicker`.
    ///
    /// An empty name is a programming error, and so are `.`, `..` and a name with a slash, which would name another
    /// directory.
    public var directory: String

    /// Creates a configuration that keeps the settings in the file `$XDG_CONFIG_HOME/<directory>/settings.json`.
    ///
    /// - Parameter directory: The name of the application's directory in the user's configuration directory.
    public init(directory: String) {
        self.directory = directory
    }

    /// Why the configuration names no directory, or `nil` if it names one.
    var problem: String? {
        if directory.isEmpty || directory == "." || directory == ".." {
            return "The directory of the user settings on Linux is \"\(directory)\""
        }
        if directory.contains("/") {
            return "The directory of the user settings on Linux, \"\(directory)\", has a slash"
        }
        return nil
    }

    /// The settings' file, in the configuration directory that the environment's `XDG_CONFIG_HOME` names, or in
    /// `home`'s `.config` if it doesn't name an absolute path.
    func fileURL(environment: [String: String], home: URL) -> URL {
        let configuration = environment["XDG_CONFIG_HOME"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }
        return (configuration ?? home.appending(path: ".config", directoryHint: .isDirectory))
            .appending(path: directory, directoryHint: .isDirectory)
            .appending(path: "settings.json", directoryHint: .notDirectory)
    }
}
