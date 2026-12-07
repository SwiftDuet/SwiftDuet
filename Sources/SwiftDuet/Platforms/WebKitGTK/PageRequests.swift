import Foundation

// MARK: - PageRequests

/// Answers the requests of a WebKitGTK page to SwiftDuet's own origin, and keeps those that wait for the page's
/// provider.
@MainActor
final class PageRequests {
    /// The requests that wait for the page's provider, and the tasks that answer them, by number.
    private var waiting: [Int: (request: SchemeRequest, task: Task<Void, Never>)] = [:]
    /// The number of the last request that waited for the page's provider.
    private var lastNumber = 0

    /// Answers a request with an error at once, or with the response of the page's provider when it comes.
    ///
    /// - Parameters:
    ///   - request: The request.
    ///   - content: What SwiftDuet serves for the page.
    ///   - contentSecurityPolicy: The window's `Content-Security-Policy` for HTML.
    ///   - windowName: The window's class name, for log messages.
    func answer(
        _ request: SchemeRequest,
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
            Self.respond(to: request, with: response)
        case let .later(pending):
            lastNumber += 1
            let number = lastNumber
            let task = Task {
                let response = await pending.response(windowName: windowName)
                // A request that was cancelled meanwhile has been ended.
                guard waiting.removeValue(forKey: number) != nil, let response else {
                    return
                }
                Self.respond(to: request, with: response)
            }
            waiting[number] = (request, task)
        }
    }

    /// Cancels every request that waits for the page's provider: their page is gone.
    func cancelAll() {
        let cancelled = waiting.values
        waiting.removeAll()
        for (request, task) in cancelled {
            task.cancel()
            GTKThread.post {
                request.cancel()
            }
        }
    }

    /// Sends a response to a request of the page, on GTK's thread.
    private static func respond(to request: SchemeRequest, with response: SchemeResponse) {
        GTKThread.post {
            request.respond(with: response)
        }
    }
}
