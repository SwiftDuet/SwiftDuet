import Foundation

/// A web origin: scheme, host and port.
///
/// Each port provides `app`, the origin from which SwiftDuet serves `.local`, `.literal` and `.other` pages.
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

    /// The origin of a URL, or `nil` if it has none (for example, `mailto:` and `about:` URLs).
    init?(_ url: URL) {
        guard let scheme = url.scheme, let host = url.host(percentEncoded: false), !host.isEmpty else {
            return nil
        }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    var description: String {
        let host = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    /// The characters that a name or a value of a query item keeps as they are: those that a query allows, without
    /// those that separate its items, `+`, which forms read as a space, and `#`.
    private static let queryItemAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))

    /// A URL in this origin, at `path`, written without percent-encoding, with a query of `queryItems`, if there are
    /// any.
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

    /// A name or a value of a query item, percent-encoded so that it comes back as it was written.
    private static func encodeQueryText(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: queryItemAllowed) ?? ""
    }

    /// The port that a URL with `scheme` uses when it names none.
    private static func defaultPort(of scheme: String) -> Int? {
        switch scheme {
        case "http", "ws": 80
        case "https", "wss": 443
        default: nil
        }
    }
}
