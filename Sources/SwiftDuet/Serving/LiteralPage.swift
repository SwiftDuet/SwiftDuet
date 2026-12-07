import Foundation
import MIMETypes

// MARK: - LiteralPage

/// A small page generated in code, as UTF-8 HTML.
///
/// The HTML is served as the root of SwiftDuet's origin, whatever the request's query, or the part of it that a range
/// asks for; any other path is not found. The window starts at the root, with the query that ``startQueryItems`` gives,
/// which the page's scripts read from `location.search`.
///
/// ```swift
/// override var page: any Page {
///     LiteralPage(html: "<h1>Hello</h1>")
/// }
/// ```
public struct LiteralPage: Page {
    /// The content.
    let body: Data
    /// The content's MIME type.
    let mimeType: String
    /// The items of the query with which the window starts, such as `theme=dark` in `/?theme=dark`.
    public let startQueryItems: [URLQueryItem]

    /// Creates a page of the given HTML, in UTF-8.
    ///
    /// ```swift
    /// LiteralPage(html: Data("<h1>Hello</h1>".utf8))
    /// ```
    ///
    /// - Parameters:
    ///   - html: The page's HTML, in UTF-8.
    ///   - queryItems: The items of the query with which the window starts, without percent-encoding; none by default.
    public init(html: Data, queryItems: [URLQueryItem] = []) {
        self.init(html, mimeType: MIMEType.html, queryItems: queryItems)
    }

    /// Creates a page of the given HTML, which is served in UTF-8.
    ///
    /// ```swift
    /// await present(.print(.page(LiteralPage(html: report))))
    /// LiteralPage(html: chart, queryItems: [URLQueryItem(name: "theme", value: "dark")])
    /// ```
    ///
    /// - Parameters:
    ///   - html: The page's HTML.
    ///   - queryItems: The items of the query with which the window starts, without percent-encoding; none by default.
    public init(html: String, queryItems: [URLQueryItem] = []) {
        self.init(Data(html.utf8), mimeType: MIMEType.html, queryItems: queryItems)
    }

    /// Creates a page of the given content, of the given MIME type, such as a PDF document to print, which starts with
    /// the given query.
    init(_ body: Data, mimeType: String, queryItems: [URLQueryItem] = []) {
        self.body = body
        self.mimeType = mimeType
        startQueryItems = queryItems
    }

    /// Returns the content at the root, whatever the query, a part of it, or `404 Not Found` at any other path.
    ///
    /// - Parameter request: The request, at SwiftDuet's origin.
    /// - Returns: The content, the part of it that the request's range asks for, or ``PageResponse/notFound``.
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
