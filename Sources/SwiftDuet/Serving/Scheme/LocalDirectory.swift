import Foundation

/// Sandboxed root directory (and subdirectories) served by a ``LocalPage``.
struct LocalDirectory: Hashable {
    enum Resolution: Equatable {
        case file(URL)
        case notFound
        /// The path attempts to escape the root directory.
        case forbidden
    }

    /// Canonical root directory with symlinks resolved.
    let root: URL

    /// Creates a directory handle rooted at `root` after resolving symlinks (and Windows junctions or mapped drives).
    init(root: URL) {
        self.root = root.platformResolvingSymlinksInPath
    }

    /// Resolves a request path such as `/assets/main.js` within ``root``.
    ///
    /// Rejects path traversal (`..`, `%2e%2e`, `%2f`), symlinks escaping ``root``, and (on Windows) paths containing
    /// `\\` or `:` or reserved DOS device names such as `NUL`.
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
            default: url.appendPathComponent(decoded, isDirectory: false)
            }
        }

        let resolved = url.platformResolvingSymlinksInPath
        let rootPath = root.decodedPath
        let resolvedPath = resolved.decodedPath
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

    /// Returns whether `name` is a plain file or directory component (always `true` outside Windows).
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
        /// Reserved Windows DOS device names rejected regardless of extension.
        private static let deviceNames: Set<String> = {
            let numbers = (0 ... 9).map(String.init) + ["¹", "²", "³"]
            return Set(["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"] + numbers.flatMap { ["COM" + $0, "LPT" + $0] })
        }()
    #endif
}
