import Foundation

// MARK: - PageRequests

/// Answers requests to SwiftDuet's own origin from a WebKitGTK page, tracking pending custom-provider tasks so they can
/// be cancelled if the page changes or closes.
@MainActor
final class PageRequests {
    /// Active provider requests and their response tasks, keyed by sequence number.
    private var waiting: [Int: (request: SchemeRequest, task: Task<Void, Never>)] = [:]
    /// Sequence number of the most recently started provider request task.
    private var lastNumber = 0

    /// Responds to `request` immediately (for static content or errors), or starts an async task to await a custom
    /// provider's response.
    ///
    /// - Parameters:
    ///   - request: Intercepted URI scheme request.
    ///   - content: Page content served by SwiftDuet.
    ///   - contentSecurityPolicy: Window's `Content-Security-Policy` header applied to HTML responses.
    ///   - windowName: Window class name for log messages.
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
                // Request was already cancelled and removed while waiting for the provider.
                guard waiting.removeValue(forKey: number) != nil, let response else {
                    return
                }
                Self.respond(to: request, with: response)
            }
            waiting[number] = (request, task)
        }
    }

    /// Cancels all pending provider tasks and scheme requests because the page is navigating away or tearing down.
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

    /// Finishes `request` with `response` on the GTK thread.
    private static func respond(to request: SchemeRequest, with response: SchemeResponse) {
        GTKThread.post {
            request.respond(with: response)
        }
    }
}
