import Foundation

// MARK: - PageRequests

/// Handles requests to SwiftDuet's own origin from a WebView2 page, tracking asynchronous provider responses so they
/// can be cancelled if the page changes or closes.
@MainActor
final class PageRequests {
    /// Active provider response tasks keyed by sequence number.
    private var answers: [Int: Task<Void, Never>] = [:]
    /// Sequence number of the most recently started provider response task.
    private var lastAnswer = 0

    /// Responds to `request` immediately (for static content or errors), or starts an async task to wait for a custom
    /// provider's response.
    ///
    /// - Parameters:
    ///   - request: Intercepted resource request.
    ///   - content: Page content served by SwiftDuet.
    ///   - contentSecurityPolicy: Window's `Content-Security-Policy` header applied to HTML responses.
    ///   - windowName: Window class name for log messages.
    func answer(
        _ request: ResourceRequest,
        content: SchemeResponse.Content,
        contentSecurityPolicy: String?,
        windowName: String
    ) {
        let url = request.url.flatMap { URL(string: $0) }
        let answer = SchemeResponse.answer(
            url: url,
            method: request.method,
            range: request.range,
            content: url == nil ? .none : content,
            contentSecurityPolicy: contentSecurityPolicy
        )
        switch answer {
        case let .now(response):
            respond(to: request, with: response)
        case let .later(pending):
            lastAnswer += 1
            let number = lastAnswer
            answers[number] = Task {
                let response = await pending.response(windowName: windowName)
                // Unanswered requests are abandoned automatically when `request` is deallocated.
                guard answers.removeValue(forKey: number) != nil, let response else {
                    return
                }
                respond(to: request, with: response)
            }
        }
    }

    /// Cancels all in-flight provider tasks because the page is navigating away or tearing down.
    func cancelAll() {
        for answer in answers.values {
            answer.cancel()
        }
        answers.removeAll()
    }

    /// Writes `response` back to the WebView2 resource request.
    private func respond(to request: ResourceRequest, with response: SchemeResponse) {
        request.respond(
            status: response.statusCode,
            reason: response.reason,
            headers: response.headers,
            body: response.body
        )
    }
}
