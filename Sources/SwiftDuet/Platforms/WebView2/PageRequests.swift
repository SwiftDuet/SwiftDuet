import Foundation
import WindowsLayerBindings

// MARK: - PageRequests

/// Answers the requests of a WebView2 page to SwiftDuet's own origin, and keeps those that wait for the page's
/// provider.
@MainActor
final class PageRequests {
    /// The answers that wait for the page's provider, by number.
    private var answers: [Int: Task<Void, Never>] = [:]
    /// The number of the last answer that waited for the page's provider.
    private var lastAnswer = 0

    /// Answers a request with an error at once, or with the response of the page's provider when it comes.
    ///
    /// - Parameters:
    ///   - request: The request.
    ///   - content: What SwiftDuet serves for the page.
    ///   - contentSecurityPolicy: The window's `Content-Security-Policy` for HTML.
    ///   - windowName: The window's class name, for log messages.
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
                // A request that isn't answered is abandoned when it's released.
                guard answers.removeValue(forKey: number) != nil, let response else {
                    return
                }
                respond(to: request, with: response)
            }
        }
    }

    /// Cancels every answer that waits for the page's provider: their page is gone.
    func cancelAll() {
        for answer in answers.values {
            answer.cancel()
        }
        answers.removeAll()
    }

    /// Sends a response to a request of the page.
    private func respond(to request: ResourceRequest, with response: SchemeResponse) {
        request.respond(
            status: response.statusCode,
            reason: response.reason,
            headers: response.headers,
            body: response.body
        )
    }
}
