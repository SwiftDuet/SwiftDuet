import Foundation
import WindowsLayer

// MARK: - URL + Path

extension URL {
    /// File path formatted for Windows (e.g. `C:\Users`).
    var windowsPath: String {
        var path = path(percentEncoded: false)
        // Strip the leading `/` that file URLs place before a drive letter.
        if path.first == "/", path.dropFirst(2).first == ":" {
            path.removeFirst()
        }
        return path.replacing("/", with: "\\")
    }

    /// Resolves symbolic links, junctions, and mapped drives using the Win32 API for server path enforcement, falling
    /// back to `self` if the path does not exist.
    ///
    /// Foundation's `resolvingSymlinksInPath()` and `standardizedFileURL` corrupt UNC paths (`//server/share` becomes
    /// `/server/share`) and do not resolve mapped drives.
    var platformResolvingSymlinksInPath: URL {
        guard let path = URL.finalWindowsPath(of: windowsPath) else {
            return self
        }
        return URL(fileURLWithPath: path, isDirectory: hasDirectoryPath)
    }

    /// Resolves symlinks, junctions, and mapped drives for an existing Windows path (`C:\Users` or
    /// `\\server\share\directory`), returning `nil` if the path cannot be opened (typically because it does not exist).
    ///
    /// - Parameter path: Windows-style path.
    static func finalWindowsPath(of path: String) -> String? {
        path.withUTF16Text { path in
            var buffer = [UInt16](repeating: 0, count: 1024)
            var length = WLFinalPath(path, &buffer, buffer.count)
            if length >= buffer.count {
                buffer = [UInt16](repeating: 0, count: length)
                length = WLFinalPath(path, &buffer, buffer.count)
            }
            guard length > 0, length < buffer.count else {
                return nil
            }
            return withoutLongPrefix(String(decoding: buffer.prefix(length), as: UTF16.self))
        }
    }

    /// Strips the Win32 `\\?\` or `\\?\UNC\` extended-length prefix from a resolved path.
    private static func withoutLongPrefix(_ path: String) -> String {
        if path.hasPrefix(#"\\?\UNC\"#) {
            return #"\\"# + path.dropFirst(8)
        }
        if path.hasPrefix(#"\\?\"#) {
            return .init(path.dropFirst(4))
        }
        return path
    }
}
