import Foundation
import PathWorks

// MARK: - FileSystem

/// The file operations of sd-cli bundle, which throw ``BundlerError`` with the path in the message.
enum FileSystem {
    /// Whether something is at a location.
    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    /// Creates a directory and its parents, if it isn't there.
    static func createDirectory(_ path: String) throws(BundlerError) {
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        catch {
            throw BundlerError("\(path) can't be created: \(error.localizedDescription)")
        }
    }

    /// Copies a file or a directory, with what's in it, replacing what's at the destination.
    ///
    /// The copy keeps the source's permissions, and its owner can write it unless `keepingPermissions` is `true`: what
    /// sd-cli bundle copies from a read-only place, such as a checkout of SwiftPM, isn't read-only in the
    /// distributable.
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

    /// Lets the owner write a file, or a directory and what's in it, keeping the other permissions; symbolic links, and
    /// what they lead to, are left as they are.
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
        /// Copies a file, or a directory with what's in it, with the directories that links and junctions lead to
        /// copied as directories: Foundation's `copyItem` stops at a junction, which a checkout has where git can't
        /// make symbolic links.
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

    /// Removes a file or a directory, with what's in it.
    static func remove(_ path: String) throws(BundlerError) {
        do {
            try FileManager.default.removeItem(atPath: path)
        }
        catch {
            throw BundlerError("\(path) can't be removed: \(error.localizedDescription)")
        }
    }

    /// Removes the files of a name from a directory and from every directory in it.
    ///
    /// - Parameters:
    ///   - name: The files' name, such as `.gitignore`.
    ///   - directory: The directory.
    /// - Returns: How many files were removed.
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

    /// Writes bytes to a file.
    static func write(_ data: Data, to path: String) throws(BundlerError) {
        do {
            try data.write(to: Paths.url(path))
        }
        catch {
            throw BundlerError("\(path) can't be written: \(error.localizedDescription)")
        }
    }

    /// The bytes of a file.
    static func read(_ path: String) throws(BundlerError) -> [UInt8] {
        do {
            return try [UInt8](Data(contentsOf: Paths.url(path)))
        }
        catch {
            throw BundlerError("\(path) can't be read: \(error.localizedDescription)")
        }
    }

    /// Lets everyone run a file, and only its owner write it: the permissions `rwxr-xr-x`.
    static func makeExecutable(_ path: String) throws(BundlerError) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        catch {
            throw BundlerError("\(path) can't be made executable: \(error.localizedDescription)")
        }
    }

    /// A path with every symbolic link in it resolved, so that two paths of the same file compare equal; a path that
    /// doesn't exist stays as it is.
    static func resolvingSymlinks(_ path: String) -> String {
        Paths.url(path).resolvingSymlinksInPath().path
    }

    /// The names of what's in a directory, sorted.
    static func contents(of directory: String) throws(BundlerError) -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
        }
        catch {
            throw BundlerError("\(directory) can't be read: \(error.localizedDescription)")
        }
    }

    /// A new, empty temporary directory, which the caller removes.
    static func temporaryDirectory() throws(BundlerError) -> String {
        let path = Paths.absolute(FileManager.default.temporaryDirectory.path)
            .appendingPathComponent("sd-cli-bundle-\(UUID().uuidString)")
        try createDirectory(path)
        return path
    }
}
