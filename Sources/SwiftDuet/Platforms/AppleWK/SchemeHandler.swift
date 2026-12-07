import WebKit

// MARK: - SchemeHandler

/// Serves `be://be.localhost` to a window's webview.
@MainActor
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    var content = SchemeResponse.Content.none
    private weak var window: Window?
    /// The answers that wait for the page's provider, by the task of WebKit's that each one answers.
    private var answers: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// The window's class name, for log messages.
    private var windowName: String {
        window.map { String(describing: type(of: $0)) } ?? "Window"
    }

    /// Creates a handler that serves the pages of `window`.
    init(window: Window) {
        self.window = window
    }

    /// Answers a request with an error at once, or with the response of the page's provider when it comes.
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let answer = SchemeResponse.answer(
            url: urlSchemeTask.request.url,
            method: urlSchemeTask.request.httpMethod,
            range: urlSchemeTask.request.value(forHTTPHeaderField: "Range"),
            content: content,
            contentSecurityPolicy: window?.contentSecurityPolicy
        )
        switch answer {
        case let .now(response):
            send(response, to: urlSchemeTask)
        case let .later(pending):
            let id = ObjectIdentifier(urlSchemeTask)
            let windowName = windowName
            answers[id] = Task {
                let response = await pending.response(windowName: windowName)
                // WebKit raises an exception if a task that it stopped receives anything.
                guard answers.removeValue(forKey: id) != nil else {
                    return
                }
                if let response {
                    send(response, to: urlSchemeTask)
                }
                else {
                    urlSchemeTask.didFailWithError(URLError(.cancelled))
                }
            }
        }
    }

    /// Cancels the answer that waits for the page's provider, if there's one: WebKit no longer wants it.
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        answers.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    /// Cancels every answer that waits for the page's provider, so nothing reaches the webview afterwards.
    func cancelAll() {
        for answer in answers.values {
            answer.cancel()
        }
        answers.removeAll()
    }

    /// Sends a response to one of WebKit's tasks, and finishes it.
    private func send(_ response: SchemeResponse, to urlSchemeTask: any WKURLSchemeTask) {
        guard let httpResponse = HTTPURLResponse(
            url: response.url,
            statusCode: response.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: response.headers
        ) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse))
            return
        }
        urlSchemeTask.didReceive(httpResponse)
        if !response.body.isEmpty {
            urlSchemeTask.didReceive(response.body)
        }
        urlSchemeTask.didFinish()
    }
}
