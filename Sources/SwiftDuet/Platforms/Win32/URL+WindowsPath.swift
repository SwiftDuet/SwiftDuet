import Foundation
import WindowsLayer

// MARK: - URL + Path

extension URL {
    /// The path of a file URL as Windows writes it, such as `C:\Users`.
    var windowsPath: String {
        var path = path(percentEncoded: false)
        // The path of a file URL starts with a slash, before the drive.
        if path.first == "/", path.dropFirst(2).first == ":" {
            path.removeFirst()
        }
        return path.replacing("/", with: "\\")
    }

    /// The file URL with its symbolic links, junctions and mapped drives resolved, as the system has it, for the rules
    /// of the server; the URL as it is if the file or directory doesn't exist.
    ///
    /// Foundation's `resolvingSymlinksInPath()` and `standardizedFileURL` turn a network path, `//server/share`, into
    /// one that doesn't exist, `/server/share`, and a mapped drive leads to one.
    var platformResolvingSymlinksInPath: URL {
        guard let path = URL.finalWindowsPath(of: windowsPath) else {
            return self
        }
        return URL(fileURLWithPath: path, isDirectory: hasDirectoryPath)
    }

    /// The path of a file or directory that exists, after following its symbolic links, junctions and mapped drives, as
    /// Windows writes it: `C:\Users`, or `\\server\share\directory` for one on the network; `nil` if the file or
    /// directory can't be opened, usually because it doesn't exist.
    ///
    /// - Parameter path: The path, as Windows writes it.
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

    /// A path without the prefix of long paths, `\\?\`, which the system's final paths have.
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
