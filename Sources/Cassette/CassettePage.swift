import CassetteFormat
import Foundation
import SwiftDuet

// MARK: - CassettePage

/// A page served from a ``Cassette``, such as one embedded in the executable: the files in the directory of its index
/// file, in the cassette.
///
/// The page serves the directory of the index file inside the cassette, with its subdirectories, as ``LocalPage``
/// serves a directory on disk: the page loads its scripts, styles and images with relative paths. A cassette can hold
/// several pages, each in a directory of its own. The window starts at the index file, such as `/index.html`, with the
/// query that ``startQueryItems`` gives, which the page's scripts read from `location.search`. A request's query
/// doesn't change which file answers it, so `app.js?v=2` is `app.js`.
///
/// ```swift
/// import Cassette
/// import SwiftDuet
///
/// override var page: any Page {
///     CassettePage(embedded: "Main", index: "settings/index.html")
/// }
///
/// CassettePage(queryItems: [URLQueryItem(name: "tab", value: "general")])
/// ```
///
/// Each file is served with the MIME type that the cassette records for it. A request for a file that isn't there is
/// answered with `404 Not Found`, and one for a path that leaves the index file's directory, with `..` or an encoding
/// of it or of `/`, with `403 Forbidden`. Audio and video are answered a part at a time, as ``LocalPage`` answers them,
/// of at most a mebibyte each. A compressed file whose block can't be decompressed is answered with
/// `500 Internal Server Error`.
///
/// Each request is answered away from the main actor, so the files that a page asks for at once, such as its scripts,
/// styles and fonts, are decompressed in parallel.
public struct CassettePage: Page {
    /// The most bytes that a response to a range request carries: media ask for the rest with other requests.
    static let partLimit = 1 << 20

    /// The cassette, or `nil` if ``init(embedded:index:)`` found none.
    public let cassette: Cassette?
    /// The path of the index file in the cassette, such as `index.html` or `settings/index.html`.
    public let index: String
    /// The items of the query with which the window starts, such as `tab=general` in `/index.html?tab=general`.
    public let startQueryItems: [URLQueryItem]
    /// The components of the index file's directory in the cassette, which the page serves.
    private let directory: [String]

    /// Creates a page that serves the directory of the given index file in a cassette.
    ///
    /// An index file that the cassette doesn't have is a programming error; in release builds, the page answers its
    /// requests as usual, and the window starts with `404 Not Found`.
    ///
    /// ```swift
    /// let cassette = try Cassette(contentsOf: file)
    /// CassettePage(cassette, index: "help/index.html")
    /// ```
    ///
    /// - Parameters:
    ///   - cassette: The cassette.
    ///   - index: The path of the index file in the cassette, without a `/` at its start; `index.html` by default.
    ///   - queryItems: The items of the query with which the window starts, without percent-encoding; none by default.
    public init(_ cassette: Cassette, index: String = "index.html", queryItems: [URLQueryItem] = []) {
        self.init(cassette: cassette, index: index, queryItems: queryItems)
        if cassette.entry(at: index) == nil {
            programmingError("\(cassette) has no index file \(index)")
        }
    }

    /// Creates a page that serves the directory of the given index file in the cassette embedded in the executable
    /// under the given name.
    ///
    /// A name that no embedded cassette has, and an index file that the cassette doesn't have, are programming errors;
    /// in release builds, the page answers every request with `404 Not Found`, or as usual.
    ///
    /// ```swift
    /// CassettePage()                          // the cassette Main
    /// CassettePage(embedded: "Settings")
    /// CassettePage(embedded: "Settings", queryItems: [URLQueryItem(name: "tab", value: "general")])
    /// ```
    ///
    /// - Parameters:
    ///   - name: The cassette's name, its file's name without `.cassette`; `Main` by default.
    ///   - index: The path of the index file in the cassette, without a `/` at its start; `index.html` by default.
    ///   - queryItems: The items of the query with which the window starts, without percent-encoding; none by default.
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

    /// The path of the index file's name, such as `/index.html`, where the window starts.
    public var startPath: String {
        "/" + (index.split(separator: "/").last.map(String.init) ?? "")
    }

    /// Returns a Boolean value that indicates whether two pages show the same index file of the same cassette, with the
    /// same query.
    ///
    /// - Parameters:
    ///   - lhs: A page.
    ///   - rhs: Another page.
    /// - Returns: `true` if the pages have the same cassette, index file and query.
    public static func == (lhs: CassettePage, rhs: CassettePage) -> Bool {
        lhs.cassette == rhs.cassette && lhs.index == rhs.index && lhs.startQueryItems == rhs.startQueryItems
    }

    /// Hashes the cassette, the index file and the query into the given hasher.
    ///
    /// - Parameter hasher: The hasher to use.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(cassette)
        hasher.combine(index)
        hasher.combine(startQueryItems)
    }

    /// Returns the file at the request's path, a part of it, or an error, read away from the main actor.
    ///
    /// - Parameter request: The request, at SwiftDuet's origin.
    /// - Returns: The file, the part of it that the request's range asks for, `403 Forbidden` for a path that leaves
    /// the directory, ``PageResponse/notFound``, or `500 Internal Server Error` for a compressed file whose block can't
    /// be decompressed.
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

    /// The path in the cassette that `request` asks for, or `nil` if it tries to leave the directory: with `..`, or
    /// with an encoding of `/` or of NUL. Only a component with a `%` is decoded.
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
