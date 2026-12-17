import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif os(Windows)
    import WinSDK
#endif

// MARK: - FileReplacement

/// Puts a file that was written beside its destination in its place, in one step.
package enum FileReplacement {
    /// Moves `file` to `destination`, replacing the file that's there, if any, in one step, so that `destination` is
    /// always either the file before or the new one, even if the process stops halfway.
    ///
    /// `file` must be on the same volume as `destination`, as it is when it was written beside it. A symbolic link at
    /// `destination` is replaced itself, not the file that it points to, and so is one that points to nothing. A
    /// directory at `destination` is never replaced: that throws, and leaves both where they are.
    ///
    /// - Parameters:
    ///   - file: The file to move, written beside `destination`.
    ///   - destination: Where to move it.
    /// - Throws: ``CassetteFormatError`` when `destination` is a directory or `file` can't be moved there.
    package static func move(_ file: URL, to destination: URL) throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
        if attributes?[.type] as? FileAttributeType == .typeDirectory {
            throw CassetteFormatError(.files, "\(destination.path) is a directory")
        }
        #if os(Windows)
            let moved = path(of: file).withCString(encodedAs: UTF16.self) { source in
                path(of: destination).withCString(encodedAs: UTF16.self) { target in
                    MoveFileExW(source, target, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
                }
            }
            guard moved else {
                throw CassetteFormatError(
                    .files,
                    "\(file.path) can't be moved to \(destination.path): error \(GetLastError())"
                )
            }
        #else
            guard rename(path(of: file), path(of: destination)) == 0 else {
                let reason = String(cString: strerror(errno))
                throw CassetteFormatError(.files, "\(file.path) can't be moved to \(destination.path): \(reason)")
            }
        #endif
    }

    /// The path of `url` as the system's functions take it.
    private static func path(of url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }
}
