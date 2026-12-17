import Foundation

/// A web origin consisting of scheme, host, and optional port.
///
/// Each platform port defines `app`, the custom origin from which SwiftDuet serves local, literal, and custom pages.
struct Origin: Hashable, CustomStringConvertible {
    let scheme: String
    let host: String
    /// `nil` for the scheme's default port.
    let port: Int?

    /// Creates an origin, normalising case, IPv6 brackets and the default port.
    init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme.lowercased()
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        self.host = host
        self.port = port == Self.defaultPort(of: self.scheme) ? nil : port
    }

    /// Extracts an origin from `url`, or returns `nil` if it lacks a scheme or host (e.g., `mailto:` or `about:`).
    init?(_ url: URL) {
        guard let scheme = url.scheme, let host = url.decodedHost, !host.isEmpty else {
            return nil
        }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    var description: String {
        let host = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    /// Allowed characters in query item names and values: `urlQueryAllowed` minus `&`, `=`, `+` (form space), and `#`.
    private static let queryItemAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))

    /// Builds a URL under this origin with `path` and optional unencoded `queryItems`.
    func url(path: String, queryItems: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = path
        if !queryItems.isEmpty {
            components.percentEncodedQueryItems = queryItems.map {
                URLQueryItem(name: Self.encodeQueryText($0.name), value: $0.value.map(Self.encodeQueryText))
            }
        }
        guard let url = components.url else {
            preconditionFailure("SwiftDuet: could not make a URL with the path '\(path)'")
        }
        return url
    }

    /// Percent-encodes a query item name or value so it round-trips intact.
    private static func encodeQueryText(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: queryItemAllowed) ?? ""
    }

    /// Returns the default port for `scheme`, or `nil` if unknown.
    private static func defaultPort(of scheme: String) -> Int? {
        switch scheme {
        case "http", "ws": 80
        case "https", "wss": 443
        default: nil
        }
    }
}
