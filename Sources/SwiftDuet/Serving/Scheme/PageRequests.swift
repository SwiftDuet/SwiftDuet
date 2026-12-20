import Foundation

// MARK: - AnswerableRequest

/// A page's request to SwiftDuet's own origin, as the webview of Windows or Linux hands it over to be answered.
protocol AnswerableRequest: AnyObject, Sendable {
    /// Requested URL, or `nil` if unparseable.
    var url: URL? { get }
    /// HTTP method (e.g. `GET`).
    var method: String? { get }
    /// `Range` header value (e.g. `bytes=0-1023`), if present.
    var range: String? { get }

    /// Answers the request with `response`.
    @MainActor func answer(with response: SchemeResponse)

    /// Gives up the request, because its page is navigating away or tearing down.
    @MainActor func abandon()
}

// MARK: - PageRequests

/// Answers a page's requests to SwiftDuet's own origin on Windows and Linux, tracking those that wait for a custom
/// provider so they can be cancelled if the page changes or closes.
///
/// WebKit on Apple platforms also stops single requests, and fails the ones without a response, so `SchemeHandler`
/// tracks its own.
@MainActor
final class PageRequests {
    /// Active provider requests and their response tasks.
    private var waiting: [ObjectIdentifier: (request: any AnswerableRequest, task: Task<Void, Never>)] = [:]

    /// Responds to `request` immediately (for static content or errors), or starts an async task to await a custom
    /// provider's response.
    ///
    /// - Parameters:
    ///   - request: Intercepted request.
    ///   - content: Page content served by SwiftDuet.
    ///   - contentSecurityPolicy: Window's `Content-Security-Policy` header applied to HTML responses.
    ///   - windowName: Window class name for log messages.
    func answer(
        _ request: any AnswerableRequest,
        content: SchemeResponse.Content,
        contentSecurityPolicy: String?,
        windowName: String
    ) {
        let answer = SchemeResponse.answer(
            url: request.url,
            method: request.method,
            range: request.range,
            content: request.url == nil ? .none : content,
            contentSecurityPolicy: contentSecurityPolicy
        )
        switch answer {
        case let .now(response):
            request.answer(with: response)
        case let .later(pending):
            let id = ObjectIdentifier(request)
            let task = Task {
                let response = await pending.response(windowName: windowName)
                // Request was already cancelled and removed while waiting for the provider.
                guard waiting.removeValue(forKey: id) != nil, let response else {
                    return
                }
                request.answer(with: response)
            }
            waiting[id] = (request, task)
        }
    }

    /// Cancels all pending provider tasks and requests because the page is navigating away or tearing down.
    func cancelAll() {
        let cancelled = waiting.values
        waiting.removeAll()
        for (request, task) in cancelled {
            task.cancel()
            request.abandon()
        }
    }
}
