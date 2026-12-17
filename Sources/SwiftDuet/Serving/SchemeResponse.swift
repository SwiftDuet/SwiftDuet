import Foundation
import MIMETypes

// MARK: - SchemeResponse

/// Response to a request targeting the application's custom origin (section 4 of the design).
struct SchemeResponse {
    let url: URL
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    /// Standard HTTP reason phrase for `statusCode`.
    var reason: String {
        Self.reason(of: statusCode)
    }

    /// Content handled by the custom scheme (`none` for an ``ExternalPage``, or the active page).
    enum Content {
        case none
        case page(any Page)
    }

    /// Resolution of a scheme request: either ready immediately (e.g. an error) or deferred to an async page response.
    enum Answer {
        /// The response, ready to send.
        case now(SchemeResponse)
        /// A validated request deferred to the active page.
        case later(Pending)
    }

    /// Normalized request parameters: URL, optional byte range, `HEAD` flag, and window Content-Security-Policy.
    struct Request {
        let url: URL
        let range: PageRange?
        let isHead: Bool
        let contentSecurityPolicy: String?
    }

    /// Validated `GET` or `HEAD` request awaiting the page's response.
    struct Pending {
        let page: any Page
        let request: Request

        /// Awaits the page's response for `windowName`. Converts thrown errors and invalid responses to HTTP 500, and
        /// returns `nil` if the task is cancelled so nothing is sent.
        func response(windowName: String) async -> SchemeResponse? {
            let url = request.url
            let answer: PageResponse
            do {
                answer = try await page.response(to: PageRequest(
                    url: url,
                    method: request.isHead ? .head : .get,
                    range: request.range
                ))
            }
            catch {
                guard !Task.isCancelled else {
                    return nil
                }
                SDLogger.swiftDuet.warning("\(windowName): the page could not answer \(url): \(error)")
                return SchemeResponse.failure(500, for: request)
            }
            guard !Task.isCancelled else {
                return nil
            }
            if let problem = SchemeResponse.problem(of: answer, for: request.range) {
                programmingError("\(windowName): the page answered \(url) with \(problem)")
                return SchemeResponse.failure(500, for: request)
            }
            // A page may answer a `HEAD` without reading its content.
            let skippedBody = request.isHead && answer.body.isEmpty
            return SchemeResponse(
                request,
                status: answer.status,
                mimeType: answer.mimeType,
                body: answer.body,
                contentLength: skippedBody ? nil : answer.body.count,
                contentRange: answer.contentRange,
                acceptsRanges: answer.contentRange != nil
            )
        }
    }

    /// Resolves how to respond to a request for `content`. Missing URLs or methods default to `GET /`. The `Range`
    /// header is parsed only for `GET` requests (per HTTP, `HEAD` describes the full representation). Only valid
    /// requests are forwarded asynchronously to the page.
    static func answer(
        url: URL?,
        method: String?,
        range: String?,
        content: Content,
        contentSecurityPolicy: String?
    ) -> Answer {
        let method = method ?? "GET"
        let request = Request(
            url: url ?? Origin.app.url(path: "/"),
            range: method == "GET" ? PageRange(header: range) : nil,
            isHead: method == "HEAD",
            contentSecurityPolicy: contentSecurityPolicy
        )
        guard method == "GET" || request.isHead else {
            return .now(failure(405, for: request))
        }
        guard Origin(request.url) == Origin.app else {
            return .now(failure(404, for: request))
        }
        switch content {
        case .none:
            return .now(failure(404, for: request))
        case let .page(page):
            return .later(Pending(page: page, request: request))
        }
    }

    /// An error response with a plain-text body.
    static func failure(_ status: Int, for request: Request) -> SchemeResponse {
        let error = PageResponse(status: status)
        return .init(
            request,
            status: status,
            mimeType: error.mimeType,
            body: error.body,
            contentLength: error.body.count,
            contentRange: nil,
            acceptsRanges: false
        )
    }

    /// Validates a page's response against the requested `range`, returning a diagnostic message if invalid. A range
    /// request requires a partial or unsatisfiable response, whereas a full request must return the whole
    /// representation.
    static func problem(of response: PageResponse, for range: PageRange?) -> String? {
        let status = response.status
        guard (200 ... 299).contains(status) || (400 ... 599).contains(status) else {
            return "the status \(status), but only those between 200 and 299 or between 400 and 599 can be sent"
        }
        switch response.contentRange {
        case nil:
            if status == 206 {
                return "the status 206 without the part's range: make the part with PageResponse.part"
            }
            if let range, (200 ... 299).contains(status) {
                return "the whole content, with the status \(status), but the request asked only for \(range): answer "
                    + "it with PageResponse.part, or PageResponse.rangeNotSatisfiable"
            }
            return nil
        case let .part(offset, length):
            guard let range else {
                return "a part, but the request asked for the whole content"
            }
            guard status == 206 else {
                return "a part with the status \(status) instead of 206"
            }
            let count = response.body.count
            guard count > 0 else {
                return "an empty part"
            }
            let total = length ?? .max
            guard offset >= 0, total >= count, offset <= total - count else {
                let whole = length.map { "the \($0) bytes of the content" } ?? "the content"
                return "a part of \(count) bytes at \(offset), which isn't within \(whole)"
            }
            let wanted: (first: Int, last: Int?)
            if let length {
                guard let bytes = range.bytes(in: length) else {
                    return "a part, but \(range) selects nothing in the \(length) bytes of the content: answer it with "
                        + "PageResponse.rangeNotSatisfiable"
                }
                wanted = (bytes.lowerBound, bytes.upperBound - 1)
            }
            else {
                switch range {
                case let .from(first):
                    wanted = (first, nil)
                case let .between(bytes):
                    wanted = (bytes.lowerBound, bytes.upperBound)
                case .last:
                    return "a part of content of unknown length, but the request asked for its last bytes"
                }
            }
            guard offset == wanted.first else {
                return "a part at \(offset), but the request asked for \(range), which starts at \(wanted.first)"
            }
            if let last = wanted.last, offset + count - 1 > last {
                return "a part that ends at \(offset + count - 1), but the request asked for \(range), which ends at "
                    + "\(last)"
            }
            return nil
        case let .unsatisfiable(length):
            guard let range else {
                return "a range that can't be satisfied, but the request asked for the whole content"
            }
            guard status == 416 else {
                return "a range that can't be satisfied with the status \(status) instead of 416"
            }
            guard length >= 0 else {
                return "a range that can't be satisfied in content of \(length) bytes"
            }
            guard range.bytes(in: length) == nil else {
                return "a range that can't be satisfied, but \(range) selects bytes in the \(length) bytes of the content"
            }
            return nil
        }
    }

    /// Builds a response with status, MIME type, headers (`Content-Length`, `Content-Range`, `Accept-Ranges`, and HTML
    /// `Content-Security-Policy` if present), and body (always empty for `HEAD` requests).
    private init(
        _ request: Request,
        status: Int,
        mimeType: String,
        body: Data,
        contentLength: Int?,
        contentRange: PageResponse.ContentRange?,
        acceptsRanges: Bool
    ) {
        var headers = ["Content-Type": MIMEType.contentType(mimeType)]
        if let contentLength {
            headers["Content-Length"] = String(contentLength)
        }
        switch contentRange {
        case let .part(offset, length)?:
            let whole = length.map(String.init) ?? "*"
            let count = contentLength ?? body.count
            headers["Content-Range"] = "bytes \(offset)-\(offset + count - 1)/\(whole)"
        case let .unsatisfiable(length)?:
            headers["Content-Range"] = "bytes */\(length)"
        case nil:
            break
        }
        if acceptsRanges {
            headers["Accept-Ranges"] = "bytes"
        }
        if MIMEType.essence(of: mimeType) == MIMEType.html, let contentSecurityPolicy = request.contentSecurityPolicy {
            headers["Content-Security-Policy"] = contentSecurityPolicy
        }
        url = request.url
        statusCode = status
        self.headers = headers
        self.body = request.isHead ? Data() : body
    }

    /// Returns the HTTP reason phrase for `status`, or a class fallback for unlisted codes.
    static func reason(of status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 206: "Partial Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 410: "Gone"
        case 416: "Range Not Satisfiable"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        case 200 ..< 300: "Success"
        case 400 ..< 500: "Client Error"
        case 500 ..< 600: "Server Error"
        default: "Unknown"
        }
    }
}
