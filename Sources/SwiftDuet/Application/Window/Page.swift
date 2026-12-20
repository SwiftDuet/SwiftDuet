import Foundation
import MIMETypes

// MARK: - Page

/// Web content served for a ``Window``, responding to HTTP-like resource requests.
///
/// Subclasses specify their page by overriding ``Window/page``. Built-in implementations include ``LocalPage``,
/// ``LiteralPage``, ``ExternalPage``, and ``WebSitePage``. Conform to `Page` directly to serve custom sources such
/// as archives, databases, or dynamically generated assets.
///
/// SwiftDuet serves custom pages from an application origin (`be://be.localhost` on macOS and Linux, or
/// `https://be.localhost` on Windows), so frontends should use relative asset paths. Pages served on the app origin
/// automatically receive the Swift bridge and the window's ``Window/contentSecurityPolicy`` (whereas ``ExternalPage``
/// and ``WebSitePage`` load from their own external servers).
///
/// Initial navigation opens ``startPath`` (defaulting to `/`) with ``startQueryItems`` (exposed to JavaScript via
/// `location.search`). Only `GET` and `HEAD` requests to the app origin reach ``response(to:)``; other HTTP methods
/// automatically return `405 Method Not Allowed` because state mutations belong in `@Invocable` Swift methods.
/// SwiftDuet automatically populates `Content-Type`, `Content-Length`, and `Content-Security-Policy` headers and passes
/// URL query parameters via ``PageRequest/queryItems``.
///
/// Implementors handle two optional HTTP semantics to avoid unnecessary reads:
///
/// - **HEAD requests**: When ``PageRequest/method`` is ``PageRequest/Method/head``, SwiftDuet omits the body
/// regardless; handlers may return an empty body directly (SwiftDuet omits `Content-Length` in that case per HTTP).
/// - **Byte-range requests**: Audio and video players send requests with ``PageRequest/range``. Respond with
///   ``PageResponse/part(_:at:of:mimeType:)`` (starting at the range's lower bound and capped at a reasonable chunk
///   size such as 1 MiB) or ``PageResponse/rangeNotSatisfiable(length:)`` for invalid ranges.
///
/// Conformances must be `Hashable` (synthesised automatically for structs with hashable properties).
///
/// ```swift
/// /// Serves in-memory files, such as an archive extracted at launch.
/// struct MemoryFiles: Page {
///     let files: [String: Data]
///
///     func response(to request: PageRequest) async throws -> PageResponse {
///         let name = request.path == "/" ? "index.html" : String(request.path.dropFirst())
///         guard let data = files[name] else {
///             return .notFound
///         }
///         let fileExtension = URL(filePath: name).pathExtension
///         guard let range = request.range else {
///             return PageResponse(data, fileExtension: fileExtension)
///         }
///         guard let bytes = range.bytes(in: data.count) else {
///             return .rangeNotSatisfiable(length: data.count)
///         }
///         let part = bytes.prefix(1 << 20)
///         return .part(data.subdata(in: part), at: part.lowerBound, of: data.count, fileExtension: fileExtension)
///     }
/// }
///
/// final class ArchiveWindow: Window {
///     let files: [String: Data]
///
///     override var page: any Page {
///         MemoryFiles(files: files)
///     }
///
///     init(files: [String: Data]) {
///         self.files = files
///         super.init(title: "Archive")
///     }
/// }
/// ```
public protocol Page: Sendable, Hashable {
    /// Initial URL path loaded when the window attaches (for example `/index.html`; defaults to `/`).
    ///
    /// Folder-backed pages such as ``LocalPage`` typically start at `/index.html` so relative sibling links (such as
    /// `app.js`) resolve cleanly. Provide an unencoded path starting with `/` without query strings (invalid paths log
    /// a programming error and fall back to `/`); pass query parameters via ``startQueryItems`` instead.
    ///
    /// ```swift
    /// var startPath: String { "/index.html" }
    /// ```
    var startPath: String { get }

    /// Query items appended to ``startPath`` on initial load (such as `mode=compact` in `/index.html?mode=compact`;
    /// empty by default).
    ///
    /// Accessible in the frontend via `location.search` (for example `new URLSearchParams(location.search)`) and in
    /// Swift via ``PageRequest/queryItems``. Pass unencoded names and values (SwiftDuet percent-encodes reserved
    /// characters such as `&`, `=`, `+`, and `#` automatically); nil values omit `=` (such as `?debug`).
    ///
    /// ```swift
    /// var startQueryItems: [URLQueryItem] { [URLQueryItem(name: "mode", value: "compact")] }
    /// ```
    var startQueryItems: [URLQueryItem] { get }

    /// Generates an HTTP-like response for `request`.
    ///
    /// Invoked on the main actor without blocking UI; annotate implementations with `@concurrent` when doing expensive
    /// I/O or decompression. Task cancellation fires automatically if the window closes, navigates away, or cancels the
    /// resource load—check `try Task.checkCancellation()` during long work.
    ///
    /// Status codes must be `200...299` or `400...599`. Range requests must return a partial response,
    /// ``PageResponse/rangeNotSatisfiable(length:)``, or an error status; non-range requests must not return partial
    /// content. Invalid responses log a programming error and return `500 Internal Server Error`, as do thrown errors.
    ///
    /// - Parameter request: Resource request targeting SwiftDuet's application origin.
    /// - Returns: Response containing file data, a byte range, or an error status such as ``PageResponse/notFound``.
    func response(to request: PageRequest) async throws -> PageResponse
}

public extension Page {
    /// Default root start path (`/`).
    var startPath: String {
        "/"
    }

    /// Default empty initial query items (`[]`).
    var startQueryItems: [URLQueryItem] {
        []
    }
}

// MARK: - PageRequest

/// An HTTP-like resource request routed to a ``Page``.
public struct PageRequest: Sendable, Hashable {
    /// HTTP methods forwarded to a ``Page``.
    public enum Method: Sendable, Hashable {
        /// Standard resource fetch returning headers and body.
        case get
        /// Header-only fetch where the body is ignored (handlers may skip reading content).
        case head
    }

    /// Request URL on SwiftDuet's application origin (e.g. `be://be.localhost/assets/main.js?v=2`).
    public let url: URL

    /// HTTP request method (``Method/head`` expects no response body).
    public let method: Method

    /// Percent-decoded request path, always starting with `/` (e.g. `/assets/main.js`).
    ///
    /// Decoding maps `%2F` to `/`; inspect `url.path(percentEncoded: true)` (or `URLComponents.percentEncodedPath` on
    /// macOS 12) if raw encoded slashes matter.
    public let path: String

    /// Parsed URL query items in order (for example, `v=2` in `/assets/main.js?v=2`).
    public let queryItems: [URLQueryItem]

    /// Requested byte range from the `Range` header (for streaming media seeking), or `nil` for full content.
    ///
    /// Malformed or multi-range headers yield `nil` (requesting the entire resource, as HTTP permits). Respond with
    /// ``PageResponse/part(_:at:of:mimeType:)`` or ``PageResponse/rangeNotSatisfiable(length:)``.
    public let range: PageRange?

    /// Creates a request targeting `url` (useful for unit-testing ``Page`` implementations).
    ///
    /// - Parameters:
    ///   - url: Request URL on SwiftDuet's origin.
    ///   - method: HTTP method; defaults to ``Method/get``.
    ///   - range: Byte range requested, or `nil` for the complete resource.
    public init(url: URL, method: Method = .get, range: PageRange? = nil) {
        self.url = url
        self.method = method
        let path = url.decodedPath
        self.path = path.isEmpty ? "/" : path
        queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        self.range = range
    }
}

// MARK: - PageRange

/// Byte range parsed from an HTTP `Range` request header.
///
/// Ranges are expressed without knowing the total resource length; call ``bytes(in:)`` to resolve concrete bounds once
/// the total byte count is known.
public enum PageRange: Sendable, Hashable {
    /// Bytes from `offset` through the end (`bytes=500-`).
    case from(Int)
    /// Closed inclusive byte range (`bytes=500-999` -> `500 ... 999`); upper bound may exceed content length.
    case between(ClosedRange<Int>)
    /// Final `count` bytes of the resource (`bytes=-500`).
    case last(Int)

    /// Resolves this byte range against a resource of `length` bytes, clamping to available bounds.
    ///
    /// Returns `nil` when empty or out of bounds (answer with ``PageResponse/rangeNotSatisfiable(length:)``).
    ///
    /// ```swift
    /// PageRange.from(500).bytes(in: 1000)             // 500 ..< 1000
    /// PageRange.between(0 ... 4999).bytes(in: 1000)   // 0 ..< 1000
    /// PageRange.last(200).bytes(in: 1000)             // 800 ..< 1000
    /// PageRange.from(1000).bytes(in: 1000)            // nil
    /// ```
    ///
    /// - Parameter length: Total resource size in bytes.
    /// - Returns: Non-empty half-open byte range within `0 ..< length`, or `nil` if unsatisfiable.
    public func bytes(in length: Int) -> Range<Int>? {
        switch self {
        case let .from(start):
            guard start >= 0, start < length else {
                return nil
            }
            return start ..< length
        case let .between(range):
            guard range.lowerBound >= 0, range.lowerBound < length else {
                return nil
            }
            return range.lowerBound ..< min(range.upperBound, length - 1) + 1
        case let .last(count):
            guard count > 0, length > 0 else {
                return nil
            }
            return max(0, length - count) ..< length
        }
    }
}

// MARK: - PageResponse

/// The response of a ``Page`` to one of its requests.
///
/// ```swift
/// PageResponse(Data("<h1>Hello</h1>".utf8), mimeType: "text/html")
/// PageResponse.part(chunk, at: 1_048_576, of: movieLength, fileExtension: "mp4")
/// PageResponse.notFound
/// ```
public struct PageResponse: Sendable, Hashable {
    /// Byte range metadata for HTTP range responses.
    public enum ContentRange: Sendable, Hashable {
        /// Partial content starting at `offset`, with optional total content `length`.
        case part(offset: Int, length: Int?)
        /// Requested byte range did not intersect the content of `length` bytes.
        case unsatisfiable(length: Int)
    }

    /// Standard `404 Not Found` plain-text response.
    public static let notFound = PageResponse(status: 404)

    /// HTTP status code (such as `200`, `206` for partial content, or `404` when absent).
    public var status: Int

    /// MIME type of the response body (or of the full resource for partial responses).
    ///
    /// SwiftDuet appends `; charset=utf-8` to `text/*` types without parameters; types with explicit parameters (such
    /// as
    /// `text/html; charset=iso-8859-1`) are sent verbatim.
    public var mimeType: String

    /// Full response payload (or the requested byte slice for a range response).
    public var body: Data

    /// Byte range covered by ``body`` within the full resource for range responses, or `nil` otherwise.
    ///
    /// Sent as the HTTP `Content-Range` header. Partial responses use status `206`; unsatisfiable ranges use `416`.
    public var contentRange: ContentRange?

    /// Creates a response with `body` and an explicit MIME type.
    ///
    /// - Parameters:
    ///   - body: Response payload.
    ///   - mimeType: Content MIME type (such as `text/html`).
    ///   - status: HTTP status code (defaults to `200`).
    public init(_ body: Data, mimeType: String, status: Int = 200) {
        self.body = body
        self.mimeType = mimeType
        self.status = status
    }

    /// Creates a response whose MIME type is inferred from `fileExtension` (as used by ``LocalPage``).
    ///
    /// - Parameters:
    ///   - body: Response payload.
    ///   - fileExtension: Filename extension without leading dot (such as `js`); unknown extensions fall back to
    ///     `application/octet-stream`.
    ///   - status: HTTP status code (defaults to `200`).
    public init(_ body: Data, fileExtension: String, status: Int = 200) {
        self.init(body, mimeType: MIMEType.forExtension(fileExtension), status: status)
    }

    /// Creates a plain-text status response matching SwiftDuet's built-in error format (such as `403 Forbidden`).
    ///
    /// - Parameter status: HTTP status code (such as `403`).
    public init(status: Int) {
        self.init(Data("\(status) \(SchemeResponse.reason(of: status))".utf8), mimeType: "text/plain", status: status)
    }

    /// Creates a `206 Partial Content` response for a ``PageRequest/range`` request.
    ///
    /// The slice begins at the requested range start and must not exceed its end, though it may stop early (for
    /// instance returning a 1 MiB chunk when streaming media asks for the entire remaining file).
    ///
    /// - Parameters:
    ///   - body: Non-empty slice bytes.
    ///   - offset: Zero-based byte offset of the slice within the complete resource.
    ///   - length: Total byte length of the resource, or `nil` if unknown.
    ///   - mimeType: Resource MIME type (such as `video/mp4`).
    /// - Returns: A `206 Partial Content` response.
    public static func part(_ body: Data, at offset: Int, of length: Int?, mimeType: String) -> PageResponse {
        var response = PageResponse(body, mimeType: mimeType, status: 206)
        response.contentRange = .part(offset: offset, length: length)
        return response
    }

    /// Creates a `206 Partial Content` response whose MIME type is inferred from `fileExtension`.
    ///
    /// - Parameters:
    ///   - body: Non-empty slice bytes.
    ///   - offset: Zero-based byte offset of the slice within the complete resource.
    ///   - length: Total byte length of the resource, or `nil` if unknown.
    ///   - fileExtension: Filename extension without leading dot (such as `mp4`).
    /// - Returns: A `206 Partial Content` response.
    public static func part(_ body: Data, at offset: Int, of length: Int?, fileExtension: String) -> PageResponse {
        part(body, at: offset, of: length, mimeType: MIMEType.forExtension(fileExtension))
    }

    /// Creates a plain-text `416 Range Not Satisfiable` response when a requested byte range falls out of bounds.
    ///
    /// - Parameter length: Total byte length of the resource.
    /// - Returns: A `416 Range Not Satisfiable` response.
    public static func rangeNotSatisfiable(length: Int) -> PageResponse {
        var response = PageResponse(status: 416)
        response.contentRange = .unsatisfiable(length: length)
        return response
    }

    /// Maximum bytes that ``file(for:length:mimeType:read:)`` returns per range response; media players request
    /// subsequent chunks on demand.
    package static let partLimit = 1 << 20

    /// Responds to `request` with a file, whole or the byte range it asks for, capped at ``partLimit``, for the pages
    /// that serve files.
    ///
    /// - Parameters:
    ///   - request: The request for the file.
    ///   - length: The file's length in bytes.
    ///   - mimeType: The file's MIME type.
    ///   - read: Reads the given bytes of the file, only those that the response has (none for `HEAD` requests), or
    ///     returns `nil` if they can't be read.
    /// - Returns: The file's response, or `nil` if `read` returned `nil`.
    package static func file(
        for request: PageRequest,
        length: Int,
        mimeType: String,
        read: (Range<Int>) throws -> Data?
    ) rethrows -> PageResponse? {
        guard let range = request.range else {
            let body = request.method == .head ? Data() : try read(0 ..< length)
            return body.map { PageResponse($0, mimeType: mimeType) }
        }
        guard let bytes = range.bytes(in: length) else {
            return .rangeNotSatisfiable(length: length)
        }
        let part = bytes.prefix(partLimit)
        return try read(part).map { PageResponse.part($0, at: part.lowerBound, of: length, mimeType: mimeType) }
    }
}
