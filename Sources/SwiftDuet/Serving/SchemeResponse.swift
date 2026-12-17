import Foundation
import MIMETypes

// MARK: - SchemeResponse

/// The response to a request to the application's own origin (section 4 of the design).
struct SchemeResponse {
    let url: URL
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    /// What HTTP calls the status.
    var reason: String {
        Self.reason(of: statusCode)
    }

    /// What the scheme serves for the current page: nothing, for an ``ExternalPage``, or what the page answers.
    enum Content {
        case none
        case page(any Page)
    }

    /// How a request is answered: at once, with an error, or when the page has answered.
    enum Answer {
        /// The response, ready to send.
        case now(SchemeResponse)
        /// A request that the page answers.
        case later(Pending)
    }

    /// What the response depends on besides the content: the request's URL, its range and whether it's a `HEAD`, and
    /// the window's policy for HTML.
    struct Request {
        let url: URL
        let range: PageRange?
        let isHead: Bool
        let contentSecurityPolicy: String?
    }

    /// A request that the page answers, already checked: a `GET` or a `HEAD` to the application's origin.
    struct Pending {
        let page: any Page
        let request: Request

        /// Waits for the page's response to the request of the window named `windowName`. A thrown error and an invalid
        /// response become a 500. The result is `nil` if the task is cancelled, and then nothing is sent.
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

    /// Works out how to answer a request with the page's content. Without a URL or a method, the request is a `GET` of
    /// the root. `range` is the request's `Range` header, which only a `GET` has, as HTTP says: a `HEAD` asks for what
    /// a `GET` of the whole resource would get. Only a valid request for a page waits for it.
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

    /// What's wrong with a page's response to a request of `range`, or `nil` if it can be sent. A response reads no
    /// more than the request wants: a request of a range gets a part of it, and a request of the whole content no part.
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

    /// A response with the given status, MIME type and body, which is empty if a `HEAD` didn't read it. The
    /// `Content-Length` header is the length of the body that a `GET` gets, or is left out with `nil`. A part gets its
    /// `Content-Range` header, responses to ranges get `Accept-Ranges`, HTML gets the `Content-Security-Policy` header,
    /// if there's one, and `HEAD` requests get no body.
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

    /// What HTTP calls a status, or its class for one without a name here.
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
