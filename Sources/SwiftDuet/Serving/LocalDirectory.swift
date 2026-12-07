import Foundation

/// The directory that a `.local` page serves, with its subdirectories.
struct LocalDirectory: Hashable {
    enum Resolution: Equatable {
        case file(URL)
        case notFound
        /// The path tries to leave the root directory.
        case forbidden
    }

    /// The root directory, with symbolic links resolved.
    let root: URL

    /// Creates a directory that serves `root`, after resolving its symbolic links, as the platform does: on Windows,
    /// also its junctions and mapped drives.
    init(root: URL) {
        self.root = root.platformResolvingSymlinksInPath
    }

    /// Finds the file for a request path, such as `/assets/main.js`.
    ///
    /// Refuses any path that tries to leave the root: `..`, encodings such as `%2e%2e` or `%2f`, and symbolic links
    /// that point outside. On Windows, it also refuses the names that mean something else there: those with `\\` or
    /// `:`, and those of devices, such as `NUL`.
    func resolve(percentEncodedPath path: String) -> Resolution {
        var url = root
        for component in path.split(separator: "/") {
            guard let decoded = component.removingPercentEncoding,
                  !decoded.contains("/"),
                  !decoded.contains("\0"),
                  Self.isPlainName(decoded) else {
                return .forbidden
            }
            switch decoded {
            case ".": continue
            case "..": return .forbidden
            default: url.append(path: decoded, directoryHint: .notDirectory)
            }
        }

        let resolved = url.platformResolvingSymlinksInPath
        let rootPath = root.path(percentEncoded: false)
        let resolvedPath = resolved.path(percentEncoded: false)
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard resolvedPath == rootPath || resolvedPath.hasPrefix(prefix) else {
            return .forbidden
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return .notFound
        }
        return .file(resolved)
    }

    /// Whether the system takes a name as it's written, as that of a file or a directory. It's always so outside
    /// Windows.
    private static func isPlainName(_ name: String) -> Bool {
        #if os(Windows)
            // `.` and `..` are handled apart.
            if name == "." || name == ".." {
                return true
            }
            guard !name.unicodeScalars.contains(where: { $0.value < 32 || #"\:*?"<>|"#.unicodeScalars.contains($0) }),
                  !name.hasSuffix("."),
                  !name.hasSuffix(" ") else {
                return false
            }
            let base = name.prefix { $0 != "." }.uppercased().filter { $0 != " " }
            return !deviceNames.contains(base)
        #else
            return true
        #endif
    }

    #if os(Windows)
        /// The names of Windows's devices, which have them in every directory, with any extension.
        private static let deviceNames: Set<String> = {
            let numbers = (0 ... 9).map(String.init) + ["¹", "²", "³"]
            return Set(["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"] + numbers.flatMap { ["COM" + $0, "LPT" + $0] })
        }()
    #endif
}
