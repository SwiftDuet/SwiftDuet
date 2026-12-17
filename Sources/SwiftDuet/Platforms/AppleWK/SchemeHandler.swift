import WebKit

// MARK: - SchemeHandler

/// Serves `be://be.localhost` requests for a window's WebKit webview.
@MainActor
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    var content = SchemeResponse.Content.none
    private weak var window: Window?
    /// In-flight async response tasks keyed by the WebKit URL scheme task ID.
    private var answers: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Owning window class name, used in log messages.
    private var windowName: String {
        window.map { String(describing: type(of: $0)) } ?? "Window"
    }

    /// Creates a scheme handler serving pages for `window`.
    init(window: Window) {
        self.window = window
    }

    /// Serves a request synchronously from static content or asynchronously from the window's page provider.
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
                // WebKit throws an Objective-C exception if callbacks fire on a stopped task.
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

    /// Cancels the in-flight response task when WebKit stops the scheme task.
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        answers.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    /// Cancels all pending response tasks during webview teardown.
    func cancelAll() {
        for answer in answers.values {
            answer.cancel()
        }
        answers.removeAll()
    }

    /// Sends `response` headers and body to `urlSchemeTask` and marks it finished.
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
