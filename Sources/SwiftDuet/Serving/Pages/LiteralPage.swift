import Foundation
import MIMETypes

// MARK: - LiteralPage

/// A small in-memory page generated in code as UTF-8 HTML.
///
/// Serves the payload at SwiftDuet's root path `/` (supporting byte-range requests and ignoring request queries) and
/// returns `404 Not Found` for other paths. The window opens at `/` with ``startQueryItems`` exposed via
/// `location.search`.
///
/// ```swift
/// override var page: any Page {
///     LiteralPage(html: "<h1>Hello</h1>")
/// }
/// ```
public struct LiteralPage: Page {
    /// Response payload bytes.
    let body: Data
    /// Payload MIME type.
    let mimeType: String
    /// Initial query items appended when opening the window, such as `theme=dark` in `/?theme=dark`.
    public let startQueryItems: [URLQueryItem]

    /// Creates a page from UTF-8 HTML data.
    ///
    /// ```swift
    /// LiteralPage(html: Data("<h1>Hello</h1>".utf8))
    /// ```
    ///
    /// - Parameters:
    ///   - html: UTF-8 encoded HTML bytes.
    ///   - queryItems: Unencoded initial query items appended when the window opens. Defaults to empty.
    public init(html: Data, queryItems: [URLQueryItem] = []) {
        self.init(html, mimeType: MIMEType.html, queryItems: queryItems)
    }

    /// Creates a page from an HTML string served as UTF-8.
    ///
    /// ```swift
    /// await present(.print(.page(LiteralPage(html: report))))
    /// LiteralPage(html: chart, queryItems: [URLQueryItem(name: "theme", value: "dark")])
    /// ```
    ///
    /// - Parameters:
    ///   - html: HTML markup string.
    ///   - queryItems: Unencoded initial query items appended when the window opens. Defaults to empty.
    public init(html: String, queryItems: [URLQueryItem] = []) {
        self.init(Data(html.utf8), mimeType: MIMEType.html, queryItems: queryItems)
    }

    /// Creates an in-memory page with an arbitrary payload and MIME type (for example, a PDF document to print).
    init(_ body: Data, mimeType: String, queryItems: [URLQueryItem] = []) {
        self.body = body
        self.mimeType = mimeType
        startQueryItems = queryItems
    }

    /// Returns the payload (or requested byte range) at `/`, or `404 Not Found` for any other path.
    ///
    /// - Parameter request: Incoming request at SwiftDuet's origin.
    /// - Returns: The full payload, requested byte range, or ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        guard request.path == "/" else {
            return .notFound
        }
        guard let range = request.range else {
            return .init(body, mimeType: mimeType)
        }
        guard let bytes = range.bytes(in: body.count) else {
            return .rangeNotSatisfiable(length: body.count)
        }
        let part = Data(body.dropFirst(bytes.lowerBound).prefix(bytes.count))
        return .part(part, at: bytes.lowerBound, of: body.count, mimeType: mimeType)
    }
}
