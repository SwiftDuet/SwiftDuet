import Foundation
import PathWorks

// MARK: - Paths

/// Normalised path helpers using `/` separators across all platforms.
///
/// String path operations (`.` and `..` resolution) are handled in memory via `PathWorks`; filesystem queries go
/// through Foundation, ``FileSystem``, or ``Subprocess``. POSIX paths apply on macOS and Linux; Windows paths begin
/// with a drive letter (such as `C:/Users`), which Foundation and Windows CLI tools accept directly.
enum Paths {
    /// Current working directory in normalised form.
    static var currentDirectory: String {
        text(FileManager.default.currentDirectoryPath)
    }

    /// Resolves `path` against `directory` (or ``currentDirectory`` if `nil`) and lexically normalises `.` and `..`.
    ///
    /// - Parameters:
    ///   - path: Relative or absolute path string.
    ///   - directory: Base directory for relative paths (`nil` defaults to current working directory).
    /// - Returns: Normalised absolute path without a trailing `/`.
    static func absolute(_ path: String, from directory: String? = nil) -> String {
        let path = text(path)
        #if os(Windows)
            if let drive = drive(of: path) {
                return onDrive(drive, String(path.dropFirst(drive.count)))
            }
            let base = directory.map(text) ?? currentDirectory
            if let drive = drive(of: base) {
                // A path that starts with `/` is on the base's drive, from its root.
                return onDrive(drive, path.hasPrefix("/") ? path : String(base.dropFirst(drive.count)) + "/" + path)
            }
        #else
            let base = directory ?? currentDirectory
        #endif
        // PathWorks takes a leading `/` of an appended path as relative to the base, so an absolute path starts at the
        // root.
        return (path.hasPrefix("/") ? "/" : base).appendingPathComponent(path)
    }

    /// Normalises path separators (`\` → `/` on Windows) and strips Foundation's leading `/` before Windows drive
    /// letters (e.g. `/C:/Users` → `C:/Users`).
    private static func text(_ path: String) -> String {
        #if os(Windows)
            let path = path.replacing("\\", with: "/")
            if path.hasPrefix("/"), drive(of: String(path.dropFirst())) != nil {
                return String(path.dropFirst())
            }
            return path
        #else
            return path
        #endif
    }

    #if os(Windows)
        /// Leading Windows drive prefix (e.g. `C:`), or `nil`.
        private static func drive(of path: String) -> String? {
            let characters = Array(path.prefix(3))
            guard characters.count >= 2, characters[0].isASCII, characters[0].isLetter, characters[1] == ":",
                  characters.count == 2 || characters[2] == "/" else {
                return nil
            }
            return String(characters[0].uppercased()) + ":"
        }

        /// Resolves `path` relative to the root of `drive`, clamping `..` traversal to the drive root.
        private static func onDrive(_ drive: String, _ path: String) -> String {
            drive + "/".appendingPathComponent(path)
        }
    #endif

    /// Converts a normalised absolute path string into a Foundation file URL.
    static func url(_ path: String) -> URL {
        URL(fileURLWithPath: path)
    }
}

extension String {
    /// The path's last component, or the whole path if it has none, as `/`.
    var fileName: String {
        lastPathComponent ?? self
    }
}
