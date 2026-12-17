import Foundation

// MARK: - URL components backports for macOS 12

package extension URL {
    /// Percent-encoded URL path (such as `/a%2Fb`), or `""` if absent.
    ///
    /// Polyfills `path(percentEncoded: true)` for macOS 12 via `URLComponents`.
    var encodedPath: String {
        if #available(macOS 13, *) {
            return path(percentEncoded: true)
        }
        return componentsPath(percentEncoded: true)
    }

    /// Decoded URL path preserving any trailing slash (such as `/a/b/`), or `""` if absent.
    ///
    /// Polyfills `path(percentEncoded: false)` for macOS 12 via `URLComponents`, retaining trailing slashes unlike
    /// `URL.path`.
    var decodedPath: String {
        if #available(macOS 13, *) {
            return path(percentEncoded: false)
        }
        return componentsPath(percentEncoded: false)
    }

    /// Decoded host name (such as `example.com`), or `nil` if absent.
    ///
    /// Polyfills `host(percentEncoded: false)` for macOS 12 via `URL.host`.
    var decodedHost: String? {
        if #available(macOS 13, *) {
            return host(percentEncoded: false)
        }
        return host
    }

    /// Reads the URL path via `URLComponents`, implementing ``encodedPath`` and ``decodedPath`` on macOS 12.
    ///
    /// - Parameter percentEncoded: Whether to preserve percent-encoding.
    /// - Returns: The path string, or `""` if absent or unparseable.
    internal func componentsPath(percentEncoded: Bool) -> String {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return ""
        }
        return percentEncoded ? components.percentEncodedPath : components.path
    }
}
