import Foundation
import PathWorks

// MARK: - FileSystem

/// Filesystem helpers for `sd-cli bundle` that wrap failures in ``BundlerError`` with path context.
enum FileSystem {
    /// Returns whether an entry exists at `path`.
    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    /// Returns whether `path` is a directory (following a symbolic link).
    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Returns the sorted paths, relative to `directory` and with `/` as the separator, of the files inside it and its
    /// subdirectories; directories themselves aren't listed.
    ///
    /// - Throws: ``BundlerError`` if `directory` can't be read.
    static func files(below directory: String) throws(BundlerError) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: directory) else {
            throw BundlerError("\(directory) can't be read")
        }
        var files: [String] = []
        while let relative = enumerator.nextObject() as? String {
            if !isDirectory(directory.appendingPathComponent(relative)) {
                files.append(relative.replacingOccurrences(of: "\\", with: "/"))
            }
        }
        return files.sorted()
    }

    /// Creates `path` and any missing parent directories.
    static func createDirectory(_ path: String) throws(BundlerError) {
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        catch {
            throw BundlerError("\(path) can't be created: \(error.localizedDescription)")
        }
    }

    /// Copies a file or directory recursively from `source` to `destination`, replacing any existing item.
    ///
    /// Preserves source permissions and ensures owner write permission unless `keepingPermissions` is `true` (so files
    /// copied from read-only SwiftPM checkouts remain writable in the distributable).
    static func copy(_ source: String, to destination: String, keepingPermissions: Bool = false) throws(BundlerError) {
        guard exists(source) else {
            throw BundlerError("\(source) doesn't exist")
        }
        if exists(destination) {
            try remove(destination)
        }
        do {
            #if os(Windows)
                try copyFollowingLinks(source, to: destination)
            #else
                try FileManager.default.copyItem(atPath: source, toPath: destination)
            #endif
        }
        catch {
            throw BundlerError("\(source) can't be copied to \(destination): \(error.localizedDescription)")
        }
        if !keepingPermissions {
            try makeWritable(destination)
        }
    }

    /// Ensures owner write permission (`0o200`) on `path` and its non-symlink descendants, leaving other permissions
    /// and symlinks untouched.
    static func makeWritable(_ path: String) throws(BundlerError) {
        let manager = FileManager.default
        var paths = [path]
        if let enumerator = manager.enumerator(atPath: path) {
            while let relative = enumerator.nextObject() as? String {
                paths.append(path.appendingPathComponent(relative))
            }
        }
        for item in paths {
            do {
                let attributes = try manager.attributesOfItem(atPath: item)
                guard attributes[.type] as? FileAttributeType != .typeSymbolicLink,
                      let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue,
                      permissions & 0o200 == 0 else {
                    continue
                }
                try manager.setAttributes([.posixPermissions: permissions | 0o200], ofItemAtPath: item)
            }
            catch {
                throw BundlerError("\(item) can't be made writable: \(error.localizedDescription)")
            }
        }
    }

    #if os(Windows)
        /// Recursively copies files and directories while expanding NTFS junctions and symlinks (since Foundation's
        /// `copyItem` stops at junctions created by git on Windows).
        private static func copyFollowingLinks(_ source: String, to destination: String) throws {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                try FileManager.default.copyItem(atPath: source, toPath: destination)
                return
            }
            try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
            for name in try FileManager.default.contentsOfDirectory(atPath: source) {
                try copyFollowingLinks(
                    source.appendingPathComponent(name),
                    to: destination.appendingPathComponent(name)
                )
            }
        }
    #endif

    /// Recursively deletes `path`.
    static func remove(_ path: String) throws(BundlerError) {
        do {
            try FileManager.default.removeItem(atPath: path)
        }
        catch {
            throw BundlerError("\(path) can't be removed: \(error.localizedDescription)")
        }
    }

    /// Recursively deletes all files named `name` inside `directory`.
    ///
    /// - Parameters:
    ///   - name: Target file name (such as `.gitignore`).
    ///   - directory: Directory to clean.
    /// - Returns: Number of removed files.
    @discardableResult
    static func removeFiles(named name: String, in directory: String) throws(BundlerError) -> Int {
        var found: [String] = []
        if let enumerator = FileManager.default.enumerator(atPath: directory) {
            while let relative = enumerator.nextObject() as? String {
                if relative.lastPathComponent == name {
                    found.append(directory.appendingPathComponent(relative))
                }
            }
        }
        for path in found {
            try remove(path)
        }
        return found.count
    }

    /// Makes a symbolic link at `path` that leads to `target`, relative to the link's directory or absolute.
    static func link(_ path: String, to target: String) throws(BundlerError) {
        do {
            try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
        }
        catch {
            throw BundlerError("\(path) can't be linked to \(target): \(error.localizedDescription)")
        }
    }

    /// Writes `data` to `path`.
    static func write(_ data: Data, to path: String) throws(BundlerError) {
        do {
            try data.write(to: Paths.url(path))
        }
        catch {
            throw BundlerError("\(path) can't be written: \(error.localizedDescription)")
        }
    }

    /// Reads the raw bytes of `path`.
    static func read(_ path: String) throws(BundlerError) -> [UInt8] {
        do {
            return try [UInt8](Data(contentsOf: Paths.url(path)))
        }
        catch {
            throw BundlerError("\(path) can't be read: \(error.localizedDescription)")
        }
    }

    /// Sets POSIX mode `0o755` (`rwxr-xr-x`) on `path`.
    static func makeExecutable(_ path: String) throws(BundlerError) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        catch {
            throw BundlerError("\(path) can't be made executable: \(error.localizedDescription)")
        }
    }

    /// Resolves symlinks along `path` so equivalent paths compare equal (missing paths are returned unchanged).
    static func resolvingSymlinks(_ path: String) -> String {
        Paths.url(path).resolvingSymlinksInPath().path
    }

    /// Returns sorted entry names directly inside `directory`.
    static func contents(of directory: String) throws(BundlerError) -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
        }
        catch {
            throw BundlerError("\(directory) can't be read: \(error.localizedDescription)")
        }
    }

    /// Creates and returns a unique temporary directory that the caller is responsible for removing.
    static func temporaryDirectory() throws(BundlerError) -> String {
        let path = Paths.absolute(FileManager.default.temporaryDirectory.path)
            .appendingPathComponent("sd-cli-bundle-\(UUID().uuidString)")
        try createDirectory(path)
        return path
    }
}
