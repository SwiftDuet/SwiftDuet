import Foundation

// MARK: - URL's parts on macOS 12

package extension URL {
    /// The URL's path, percent-encoded as the URL has it, such as `/a%2Fb`, or an empty string if it has none.
    ///
    /// It's `path(percentEncoded: true)`, which macOS 12 lacks; there, it's read with `URLComponents`.
    var encodedPath: String {
        if #available(macOS 13, *) {
            return path(percentEncoded: true)
        }
        return componentsPath(percentEncoded: true)
    }

    /// The URL's path, decoded, such as `/a/b/`, with its last slash, or an empty string if it has none.
    ///
    /// It's `path(percentEncoded: false)`, which macOS 12 lacks; there, it's read with `URLComponents`. Unlike `path`,
    /// it keeps the last slash.
    var decodedPath: String {
        if #available(macOS 13, *) {
            return path(percentEncoded: false)
        }
        return componentsPath(percentEncoded: false)
    }

    /// The URL's host, decoded, such as `example.com`, or `nil` if it has none.
    ///
    /// It's `host(percentEncoded: false)`, which macOS 12 lacks; there, it's `host`.
    var decodedHost: String? {
        if #available(macOS 13, *) {
            return host(percentEncoded: false)
        }
        return host
    }

    /// The URL's path as `URLComponents` reads it, percent-encoded or decoded: what ``encodedPath`` and
    /// ``decodedPath`` are on macOS 12.
    ///
    /// - Parameter percentEncoded: Whether to keep the path's percent-encoding.
    /// - Returns: The path, or an empty string if the URL has none or `URLComponents` can't read it.
    internal func componentsPath(percentEncoded: Bool) -> String {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return ""
        }
        return percentEncoded ? components.percentEncodedPath : components.path
    }
}
