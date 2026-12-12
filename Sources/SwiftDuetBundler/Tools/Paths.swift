import Foundation
import PathWorks

// MARK: - Paths

/// The paths of sd-cli bundle: absolute texts, with `/` between their components.
///
/// Their text is handled by PathWorks, which resolves `.` and `..` without looking at the disk. Foundation is used only
/// to ask the system for the current directory and, through ``FileSystem`` and ``Subprocess``, to touch the disk and
/// start programs. On macOS and Linux a path is a POSIX one; on Windows, an absolute path starts with its drive
/// instead, as in `C:/Users`, which Foundation and Windows's tools take as it is.
enum Paths {
    /// The current directory.
    static var currentDirectory: String {
        text(FileManager.default.currentDirectoryPath)
    }

    /// `path` made absolute, with its `.` and `..` resolved by their text.
    ///
    /// - Parameters:
    ///   - path: A path that may be relative or absolute.
    ///   - directory: The absolute directory that a relative path is relative to; `nil` for the current directory.
    /// - Returns: The absolute path, without a trailing `/`.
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

    /// The text of a path that the system, or the user, wrote: on Windows, with `/` in place of `\`, and without the
    /// `/` that Foundation writes before a drive, as in `/C:/Users`. Elsewhere, the path itself.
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
        /// The drive that a path starts with, such as `C:`, or `nil` if it starts with none.
        private static func drive(of path: String) -> String? {
            let characters = Array(path.prefix(3))
            guard characters.count >= 2, characters[0].isASCII, characters[0].isLetter, characters[1] == ":",
                  characters.count == 2 || characters[2] == "/" else {
                return nil
            }
            return String(characters[0].uppercased()) + ":"
        }

        /// A path from the root of a drive, with `.` and `..` resolved by their text, which never go beyond it.
        private static func onDrive(_ drive: String, _ path: String) -> String {
            drive + "/".appendingPathComponent(path)
        }
    #endif

    /// The file URL of an absolute path, for the Foundation APIs that take one.
    static func url(_ path: String) -> URL {
        URL(fileURLWithPath: path)
    }
}
