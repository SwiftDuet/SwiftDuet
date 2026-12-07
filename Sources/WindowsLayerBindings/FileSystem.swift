import WindowsLayer

// MARK: - FileSystem

/// What the system knows about files.
public enum FileSystem {
    /// The path of a file or directory that exists, after following its symbolic links, junctions and mapped drives, as
    /// Windows writes it: `C:\Users`, or `\\server\share\directory` for one on the network.
    ///
    /// - Parameter path: The path, as Windows writes it.
    /// - Returns: The final path, or `nil` if the file or directory can't be opened, usually because it doesn't exist.
    public static func finalPath(of path: String) -> String? {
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
