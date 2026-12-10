import Foundation
import MIMETypes

// MARK: - Page

/// The content that a ``Window`` shows, which answers the page's requests as a web server would.
///
/// A window says which page it shows by overriding ``Window/page``. SwiftDuet comes with four kinds of page:
/// ``LocalPage``, ``LiteralPage``, ``ExternalPage`` and ``WebSitePage``. Conform to this protocol to serve a frontend
/// that isn't a directory of files: one kept in an archive or a database, or generated as it's asked for.
///
/// SwiftDuet serves pages from its own origin: `be://be.localhost` on macOS, and `https://be.localhost` on Windows. Use
/// relative paths in the frontend, because the origin differs between platforms. A page served there has the bridge and
/// the window's ``Window/contentSecurityPolicy``. ``ExternalPage``, for development, and ``WebSitePage``, a page of
/// another site, without the bridge, are the exceptions: the webview loads them from their own servers.
///
/// The page starts at the root, `/`, which it answers with its start page, as a web server answers its root, unless its
/// ``startPath`` says otherwise; ``startQueryItems`` gives the start page a query, which the frontend reads from
/// `location.search`. Only `GET` and `HEAD` requests to SwiftDuet's origin reach the page: SwiftDuet answers other
/// methods with `405 Method Not Allowed`, because the page changes the application's state only through methods marked
/// `@Invocable`. SwiftDuet adds the `Content-Type`, `Content-Length` and `Content-Security-Policy` headers. A request
/// keeps its query, which the page reads from ``PageRequest/queryItems``; the pages that come with SwiftDuet answer a
/// request as they would without it.
///
/// The page knows best how to read its content, so it reads only what each request wants:
///
/// - A request whose ``PageRequest/method`` is ``PageRequest/Method/head`` wants no body: SwiftDuet sends none. The
/// page may answer it without reading its content, with an empty body; SwiftDuet then sends no `Content-Length`, as
/// HTTP allows.
/// - Audio and video ask for their content a part at a time, to start playing early and to seek: such a request has a
///   ``PageRequest/range``, and wants only those bytes. The page answers it with
///   ``PageResponse/part(_:at:of:mimeType:)``: a part that starts where the range does and doesn't go past its end,
///   but may stop before, such as after a mebibyte when a video asks for all of itself; the media ask for the rest with
/// other requests. A range that selects nothing is answered with
///   ``PageResponse/rangeNotSatisfiable(length:)``.
///
/// A page is `Hashable`, so that two pages can be compared. A structure gets the conformance from its properties.
///
/// ```swift
/// /// Serves files kept in memory, such as those of an archive read at launch.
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
    /// The path at which the window starts, such as `/index.html`; `/` by default.
    ///
    /// A page whose start page lives in a directory with other files, such as ``LocalPage``, starts at its index file,
    /// so that the relative paths in it, such as `app.js`, resolve beside it. The path is written as it is, without
    /// percent-encoding, and starts with `/`; any other path is a programming error, and the window starts at
    /// `/`. The path has no query: a `?` in it is a programming error, and the window starts at what comes before it.
    /// Give the query with ``startQueryItems``.
    ///
    /// ```swift
    /// var startPath: String { "/index.html" }
    /// ```
    var startPath: String { get }

    /// The items of the query with which the window starts, in order, such as `mode=compact` in
    /// `/index.html?mode=compact`; none by default.
    ///
    /// The frontend reads them from `location.search`, such as with `new URLSearchParams(location.search)`, and the
    /// page from the request for its start page, in ``PageRequest/queryItems``. Names and values are written as they
    /// are, without percent-encoding: SwiftDuet encodes them, `&`, `=`, `+` and `#` included, so that they come back as
    /// they were written. An item without a value is written without `=`, such as `debug` in `?debug`.
    ///
    /// ```swift
    /// var startQueryItems: [URLQueryItem] { [URLQueryItem(name: "mode", value: "compact")] }
    /// ```
    var startQueryItems: [URLQueryItem] { get }

    /// Returns the response to a request of the page.
    ///
    /// SwiftDuet calls this method from the main actor, and waits for the response without holding up the interface.
    /// Where the method runs follows Swift's rules for asynchronous functions that aren't isolated: mark the
    /// implementation `@concurrent` to keep slow work, such as reading or decompressing a large file, off the main
    /// actor.
    ///
    /// When the response is no longer needed, because the window loads another page or closes, or because the webview
    /// stops the request, the task is cancelled; a page that does long work can stop with
    /// `try Task.checkCancellation()`. What it returns afterwards is ignored.
    ///
    /// The response's status must be between 200 and 299, or between 400 and 599. A request with a range is answered
    /// with a part, a range that can't be satisfied, or an error, such as ``PageResponse/notFound``; a request without
    /// one, never with a part. A part holds at least one byte, from where the range starts to no further than its end,
    /// within the content's length. Any other response, such as the whole content for a request with a range, is a
    /// programming error, answered with `500 Internal Server Error`. An error that the method throws is written to the
    /// log, and the page receives `500 Internal Server Error` too.
    ///
    /// - Parameter request: The request, at SwiftDuet's origin.
    /// - Returns: The response, such as a file's content, a part of it, or ``PageResponse/notFound``.
    func response(to request: PageRequest) async throws -> PageResponse
}

public extension Page {
    /// The root, `/`, where a page starts unless it says otherwise.
    var startPath: String {
        "/"
    }

    /// No query, unless a page says otherwise.
    var startQueryItems: [URLQueryItem] {
        []
    }
}

// MARK: - PageRequest

/// A request that a ``Page`` makes for one of its resources, which it answers.
public struct PageRequest: Sendable, Hashable {
    /// The HTTP methods of the requests that reach a page.
    public enum Method: Sendable, Hashable {
        /// A request for the resource.
        case get
        /// A request for what a `GET` would answer, without the body: the page needn't read its content.
        case head
    }

    /// The URL of the request, at SwiftDuet's origin, such as `be://be.localhost/assets/main.js?v=2`.
    public let url: URL

    /// The method of the request: ``Method/head`` wants no body.
    public let method: Method

    /// The path of the request, decoded, such as `/assets/main.js`; it always starts with `/`.
    ///
    /// Decoding turns `%2F` into `/`, so `/a%2Fb` and `/a/b` have the same path. When the difference matters, read the
    /// path from ``url`` with `url.path(percentEncoded: true)`, or, on macOS 12, with `URLComponents`'
    /// `percentEncodedPath`.
    public let path: String

    /// The items of the request's query, in order, such as `v=2` in `/assets/main.js?v=2`.
    public let queryItems: [URLQueryItem]

    /// The part of the resource that the request asks for, as audio and video do, or `nil` if it asks for all of it.
    ///
    /// The range comes from the request's `Range` header. A header that can't be read, or that asks for several ranges,
    /// gives `nil`: the whole resource is asked for, as HTTP allows. Answer a range with
    /// ``PageResponse/part(_:at:of:mimeType:)`` or ``PageResponse/rangeNotSatisfiable(length:)``.
    public let range: PageRange?

    /// Creates a request for a URL, such as one at SwiftDuet's origin, to test a page.
    ///
    /// - Parameters:
    ///   - url: The URL of the request.
    ///   - method: The method of the request, ``Method/get`` by default.
    ///   - range: The part of the resource that the request asks for, or `nil` for all of it.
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

/// A range of bytes that a request asks for, as audio and video do to play a part of their content.
///
/// A range is written without knowing the length of the content, so it can reach past the end; ``bytes(in:)`` gives the
/// bytes that it selects in content of a known length.
public enum PageRange: Sendable, Hashable {
    /// The bytes from an offset to the end of the content, such as `bytes=500-`.
    case from(Int)
    /// The bytes from the first offset to the last, both included, such as `500 ... 999` for `bytes=500-999`. The last
    /// may be past the end of the content.
    case between(ClosedRange<Int>)
    /// The last bytes of the content, such as `500` for `bytes=-500`.
    case last(Int)

    /// Returns the bytes that the range selects in content of the given length.
    ///
    /// A range that reaches past the end stops there. A range that selects nothing, because it starts at or after the
    /// end, or because it asks for no bytes, gives `nil`: answer it with
    /// ``PageResponse/rangeNotSatisfiable(length:)``.
    ///
    /// ```swift
    /// PageRange.from(500).bytes(in: 1000)             // 500 ..< 1000
    /// PageRange.between(0 ... 4999).bytes(in: 1000)   // 0 ..< 1000
    /// PageRange.last(200).bytes(in: 1000)             // 800 ..< 1000
    /// PageRange.from(1000).bytes(in: 1000)            // nil
    /// ```
    ///
    /// - Parameter length: The length of the content, in bytes.
    /// - Returns: The bytes of the content that the range selects, never empty, or `nil` if it selects none.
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
    /// Where the body of a response to a range request is in the whole content.
    public enum ContentRange: Sendable, Hashable {
        /// The body is the part of the content that starts at an offset; the content's length is `nil` if it isn't
        /// known.
        case part(offset: Int, length: Int?)
        /// The range that was asked for selects nothing in the content, of the given length.
        case unsatisfiable(length: Int)
    }

    /// A response that says that there's nothing at the path: `404 Not Found`, in plain text.
    public static let notFound = PageResponse(status: 404)

    /// The HTTP status, such as 200 for success, 206 for a part, or 404 when there's nothing at the path.
    public var status: Int

    /// The MIME type of the body, such as `text/html`; for a part, that of the whole content.
    ///
    /// SwiftDuet sends text as UTF-8: it adds `; charset=utf-8` to text types that have no parameters. A type with
    /// parameters, such as `text/html; charset=iso-8859-1`, is sent as it is.
    public var mimeType: String

    /// The content, or the part of it that's sent.
    public var body: Data

    /// Where ``body`` is in the whole content, for a response to a range request, or `nil` for any other response.
    ///
    /// SwiftDuet sends it as the `Content-Range` header. A part has status 206, and a range that selects nothing has
    /// status 416.
    public var contentRange: ContentRange?

    /// Creates a response with a body of the given MIME type.
    ///
    /// - Parameters:
    ///   - body: The content.
    ///   - mimeType: The MIME type of the content, such as `text/html`.
    ///   - status: The HTTP status, 200 by default.
    public init(_ body: Data, mimeType: String, status: Int = 200) {
        self.body = body
        self.mimeType = mimeType
        self.status = status
    }

    /// Creates a response with a body whose MIME type follows from a file name extension, as those of
    /// ``LocalPage`` pages do.
    ///
    /// - Parameters:
    ///   - body: The content.
    ///   - fileExtension: The extension of the file that the content comes from, such as `js`, without the dot. An
    /// unknown extension gives `application/octet-stream`.
    ///   - status: The HTTP status, 200 by default.
    public init(_ body: Data, fileExtension: String, status: Int = 200) {
        self.init(body, mimeType: MIMEType.forExtension(fileExtension), status: status)
    }

    /// Creates a response whose body says the status in plain text, as SwiftDuet's own errors do, such as
    /// `403 Forbidden`.
    ///
    /// - Parameter status: The HTTP status, such as 403.
    public init(status: Int) {
        self.init(Data("\(status) \(SchemeResponse.reason(of: status))".utf8), mimeType: "text/plain", status: status)
    }

    /// Returns a response with a part of the content, the answer to a request with a ``PageRequest/range``:
    /// `206 Partial Content`.
    ///
    /// The part starts where the request's range does, and doesn't go past its end, but may stop before, such as after
    /// a mebibyte when a video asks for all of itself from an offset: the media ask for the rest with other requests.
    ///
    /// - Parameters:
    ///   - body: The bytes of the part, at least one.
    ///   - offset: The offset of the part's first byte in the whole content.
    ///   - length: The length of the whole content, or `nil` if it isn't known.
    ///   - mimeType: The MIME type of the whole content, such as `video/mp4`.
    /// - Returns: A response with status 206 and the part.
    public static func part(_ body: Data, at offset: Int, of length: Int?, mimeType: String) -> PageResponse {
        var response = PageResponse(body, mimeType: mimeType, status: 206)
        response.contentRange = .part(offset: offset, length: length)
        return response
    }

    /// Returns a response with a part of the content, the answer to a request with a ``PageRequest/range``, whose MIME
    /// type follows from a file name extension: `206 Partial Content`.
    ///
    /// - Parameters:
    ///   - body: The bytes of the part, at least one.
    ///   - offset: The offset of the part's first byte in the whole content.
    ///   - length: The length of the whole content, or `nil` if it isn't known.
    ///   - fileExtension: The extension of the file that the content comes from, such as `mp4`, without the dot.
    /// - Returns: A response with status 206 and the part.
    public static func part(_ body: Data, at offset: Int, of length: Int?, fileExtension: String) -> PageResponse {
        part(body, at: offset, of: length, mimeType: MIMEType.forExtension(fileExtension))
    }

    /// Returns the response to a request whose ``PageRequest/range`` selects nothing in the content, because it starts
    /// at or after the end: `416 Range Not Satisfiable`, in plain text.
    ///
    /// - Parameter length: The length of the content, in bytes.
    /// - Returns: A response with status 416.
    public static func rangeNotSatisfiable(length: Int) -> PageResponse {
        var response = PageResponse(status: 416)
        response.contentRange = .unsatisfiable(length: length)
        return response
    }
}
