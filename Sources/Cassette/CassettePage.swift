import CassetteFormat
import Foundation
import SwiftDuet

// MARK: - CassettePage

/// A web page served from the directory of an index file stored inside a ``Cassette`` (such as one embedded in the
/// executable).
///
/// Serves relative script, stylesheet, and asset requests beneath the index file's directory inside the
/// cassette—similar to how ``LocalPage`` serves an on-disk directory. Multiple pages can share a single cassette under
/// separate directories. The window starts at `index` (e.g. `/index.html`) with ``startQueryItems`` exposed via
/// `location.search`; request query strings are ignored during asset resolution (`app.js?v=2` serves `app.js`).
///
/// Missing paths return `404 Not Found`; traversal attempts (`..`, `%2e%2e`, `%2f`) return `403 Forbidden`; byte-range
/// requests (capped at 1 MiB) stream audio and video on demand; and decompression failures return `500 Internal Server
/// Error`.
///
/// Concurrent requests decompress off the main actor in parallel.
public struct CassettePage: Page {
    /// Maximum bytes returned per range response; media players request subsequent chunks on demand.
    static let partLimit = 1 << 20

    /// Backing cassette, or `nil` if ``init(embedded:index:)`` could not find the named cassette.
    public let cassette: Cassette?
    /// Relative path to the index file inside the cassette (such as `index.html` or `settings/index.html`).
    public let index: String
    /// Initial query items appended when opening the window, such as `tab=general` in `/index.html?tab=general`.
    public let startQueryItems: [URLQueryItem]
    /// Directory path components inside the cassette served by this page.
    private let directory: [String]

    /// Creates a page serving the directory of `index` inside `cassette`.
    ///
    /// Passing an `index` path missing from `cassette` is a programming error (leaves the window starting on `404 Not
    /// Found` in release builds).
    ///
    /// ```swift
    /// let cassette = try Cassette(contentsOf: file)
    /// CassettePage(cassette, index: "help/index.html")
    /// ```
    ///
    /// - Parameters:
    ///   - cassette: Backing cassette archive.
    ///   - index: Relative path to the index file without a leading `/` (defaults to `"index.html"`).
    ///   - queryItems: Unencoded initial query items appended when opening the window (defaults to empty).
    public init(_ cassette: Cassette, index: String = "index.html", queryItems: [URLQueryItem] = []) {
        self.init(cassette: cassette, index: index, queryItems: queryItems)
        if cassette.entry(at: index) == nil {
            programmingError("\(cassette) has no index file \(index)")
        }
    }

    /// Creates a page serving from an embedded cassette registered under `name`.
    ///
    /// An unknown cassette name or missing `index` is a programming error (falling back to `404 Not Found` in release
    /// builds).
    ///
    /// ```swift
    /// CassettePage()                          // uses cassette "Main"
    /// CassettePage(embedded: "Settings")
    /// CassettePage(embedded: "Settings", queryItems: [URLQueryItem(name: "tab", value: "general")])
    /// ```
    ///
    /// - Parameters:
    ///   - name: Embedded cassette name (matching the `.cassette` base name; defaults to `"Main"`).
    ///   - index: Relative path to the index file without a leading `/` (defaults to `"index.html"`).
    ///   - queryItems: Unencoded initial query items appended when opening the window (defaults to empty).
    public init(embedded name: String = "Main", index: String = "index.html", queryItems: [URLQueryItem] = []) {
        guard let cassette = Cassette.embedded(name) else {
            let known = Cassette.embeddedNames
            programmingError(
                "the executable embeds no cassette named \(name)"
                    + (known.isEmpty ? "" : "; it embeds \(known.joined(separator: ", "))")
            )
            self.init(cassette: nil, index: index, queryItems: queryItems)
            return
        }
        self.init(cassette, index: index, queryItems: queryItems)
    }

    /// Creates a page of `cassette` that starts at `index` with `queryItems`, without checking that it's there.
    ///
    /// `index` is normalised to form C first, as the cassette's paths are, so that an index file written in another
    /// form is the same one.
    private init(cassette: Cassette?, index: String, queryItems: [URLQueryItem]) {
        let index = index.precomposedStringWithCanonicalMapping
        if !CassetteFormat.isValidPath(index) {
            programmingError("a cassette page's index must be a relative path without . or .., but is \"\(index)\"")
        }
        self.cassette = cassette
        self.index = index
        startQueryItems = queryItems
        directory = index.split(separator: "/").dropLast().map(String.init)
    }

    /// Initial URL path for the window (such as `/index.html`).
    public var startPath: String {
        "/" + (index.split(separator: "/").last.map(String.init) ?? "")
    }

    /// Returns whether two cassette pages share the same cassette, index path, and query items.
    ///
    /// - Parameters:
    ///   - lhs: First page.
    ///   - rhs: Second page.
    /// - Returns: `true` if cassette, index path, and query items match.
    public static func == (lhs: CassettePage, rhs: CassettePage) -> Bool {
        lhs.cassette == rhs.cassette && lhs.index == rhs.index && lhs.startQueryItems == rhs.startQueryItems
    }

    /// Hashes the cassette, index path, and query items into `hasher`.
    ///
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(cassette)
        hasher.combine(index)
        hasher.combine(startQueryItems)
    }

    /// Serves the requested asset (or byte range) concurrently off the main actor.
    ///
    /// - Parameter request: Incoming request at SwiftDuet's origin.
    /// - Returns: File response, requested byte slice, `403 Forbidden`, ``PageResponse/notFound``, or `500` on
    /// decompression failure.
    @concurrent
    public func response(to request: PageRequest) async throws -> PageResponse {
        guard let path = path(of: request) else {
            return .init(status: 403)
        }
        guard let cassette, let entry = cassette.entry(at: path) else {
            return .notFound
        }
        guard let range = request.range else {
            if request.method == .head {
                return .init(Data(), mimeType: entry.mimeType)
            }
            guard let body = cassette.contents(of: entry, in: 0 ..< entry.length) else {
                return .init(status: 500)
            }
            return .init(body, mimeType: entry.mimeType)
        }
        guard let bytes = range.bytes(in: entry.length) else {
            return .rangeNotSatisfiable(length: entry.length)
        }
        let part = bytes.prefix(Self.partLimit)
        guard let body = cassette.contents(of: entry, in: part) else {
            return .init(status: 500)
        }
        return .part(
            body,
            at: part.lowerBound,
            of: entry.length,
            mimeType: entry.mimeType
        )
    }

    /// Resolves `request`'s path inside the cassette, returning `nil` if traversal (`..`, encoded `/`, or NUL) escapes
    /// the page directory. Only percent-containing components are decoded.
    private func path(of request: PageRequest) -> String? {
        var components = directory
        for component in request.url.encodedPath.split(separator: "/") {
            let isEncoded = component.utf8.contains(UInt8(ascii: "%"))
            guard let decoded = isEncoded ? component.removingPercentEncoding : String(component),
                  !decoded.utf8.contains(UInt8(ascii: "/")), !decoded.utf8.contains(0) else {
                return nil
            }
            switch decoded {
            case ".": continue
            case "..": return nil
            default: components.append(decoded)
            }
        }
        return components.joined(separator: "/")
    }
}
