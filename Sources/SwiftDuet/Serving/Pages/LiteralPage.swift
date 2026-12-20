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
///
/// Pass `overrides` to intercept requests in code at any path (including `/`). It is called before the page responds,
/// and returning `nil` falls through to the stored payload:
///
/// ```swift
/// LiteralPage(html: #"<img src="receipt.svg">"#) { request in
///     request.path == "/receipt.svg" ? PageResponse(receipt, fileExtension: "svg") : nil
/// }
/// ```
///
/// Responses from `overrides` follow the rules of ``Page/response(to:)`` (for example, returning a partial response
/// when ``PageRequest/range`` is set). Because closures cannot be compared, pages that differ only in `overrides` are
/// equal, so ``Window/updatePage()`` keeps the page that is already loaded.
public struct LiteralPage: Page {
    /// Response payload bytes.
    let body: Data
    /// Payload MIME type.
    let mimeType: String
    /// Initial query items appended when opening the window, such as `theme=dark` in `/?theme=dark`.
    public let startQueryItems: [URLQueryItem]
    /// Optional handler invoked before the page responds; returns `nil` to fall through to the stored payload.
    let overrides: @Sendable (PageRequest) async throws -> PageResponse?

    /// Creates a page from UTF-8 HTML data.
    ///
    /// ```swift
    /// LiteralPage(html: Data("<h1>Hello</h1>".utf8))
    /// ```
    ///
    /// - Parameters:
    ///   - html: UTF-8 encoded HTML bytes.
    ///   - queryItems: Unencoded initial query items appended when the window opens. Defaults to empty.
    ///   - overrides: Handler invoked before the page responds; return `nil` to fall through to the stored payload.
    ///     Defaults to answering no requests.
    public init(
        html: Data,
        queryItems: [URLQueryItem] = [],
        overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil }
    ) {
        self.init(html, mimeType: MIMEType.html, queryItems: queryItems, overrides: overrides)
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
    ///   - overrides: Handler invoked before the page responds; return `nil` to fall through to the stored payload.
    ///     Defaults to answering no requests.
    public init(
        html: String,
        queryItems: [URLQueryItem] = [],
        overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil }
    ) {
        self.init(Data(html.utf8), mimeType: MIMEType.html, queryItems: queryItems, overrides: overrides)
    }

    /// Creates an in-memory page with an arbitrary payload and MIME type (for example, a PDF document to print).
    init(
        _ body: Data,
        mimeType: String,
        queryItems: [URLQueryItem] = [],
        overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil }
    ) {
        self.body = body
        self.mimeType = mimeType
        startQueryItems = queryItems
        self.overrides = overrides
    }

    /// Returns whether two literal pages share the same payload, MIME type, and initial query items.
    ///
    /// `overrides` is ignored because closures cannot be compared.
    ///
    /// - Parameters:
    ///   - lhs: A page to compare.
    ///   - rhs: Another page to compare.
    /// - Returns: `true` if the payload, MIME type, and query items match.
    public static func == (lhs: LiteralPage, rhs: LiteralPage) -> Bool {
        lhs.body == rhs.body && lhs.mimeType == rhs.mimeType && lhs.startQueryItems == rhs.startQueryItems
    }

    /// Hashes the payload, MIME type, and initial query items into `hasher`.
    ///
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(body)
        hasher.combine(mimeType)
        hasher.combine(startQueryItems)
    }

    /// Returns the response from `overrides` if it handles `request`, or else the payload (or requested byte range) at
    /// `/` and `404 Not Found` for any other path.
    ///
    /// - Parameter request: Incoming request at SwiftDuet's origin.
    /// - Returns: The override response, full payload, requested byte range, or ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        if let answer = try await overrides(request) {
            return answer
        }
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
