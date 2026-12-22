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
    /// Decoded path of ``root`` ending with `/`, which the path of every file inside it starts with.
    private let prefix: String

    /// Creates a directory handle rooted at `root` after resolving symlinks (and Windows junctions or mapped drives).
    init(root: URL) {
        self.root = root.platformResolvingSymlinksInPath
        let path = self.root.decodedPath
        prefix = path.hasSuffix("/") ? path : path + "/"
    }

    /// Resolves a request path such as `/assets/main.js` within ``root``.
    ///
    /// Rejects path traversal (`..`, `%2e%2e`, `%2f`), symlinks escaping ``root``, and (on Windows) paths containing
    /// `\\` or `:` or reserved DOS device names such as `NUL`.
    func resolve(percentEncodedPath path: String) -> Resolution {
        var relativePath = ""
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
            default:
                if !relativePath.isEmpty {
                    relativePath += "/"
                }
                relativePath += decoded
            }
        }
        // The root is a directory, not a file.
        guard !relativePath.isEmpty else {
            return .notFound
        }

        // Appended at once, because each append makes a new URL.
        let resolved = Self.resolvingLinks(in: root.appendingPathComponent(relativePath, isDirectory: false))
        let resolvedPath = resolved.decodedPath
        guard resolvedPath.hasPrefix(prefix) || resolvedPath + "/" == prefix else {
            return .forbidden
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return .notFound
        }
        return .file(resolved)
    }

    /// Resolves the symbolic links in `url`, which is under ``root`` and has no `.` or `..`.
    ///
    /// Such a URL is already standardised, so standardising it again, as `platformResolvingSymlinksInPath` does outside
    /// Windows, would only take longer.
    private static func resolvingLinks(in url: URL) -> URL {
        #if os(Windows)
            url.platformResolvingSymlinksInPath
        #else
            url.resolvingSymlinksInPath()
        #endif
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
