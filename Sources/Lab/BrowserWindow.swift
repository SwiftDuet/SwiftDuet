import Foundation
import LoopbackRedirect
import SwiftDuet

/// Demonstration window for browser sign-in workflows: ``Desktop/openExternally(_:)`` to launch URLs in the system
/// browser or another handler app, and `LoopbackRedirect` to capture callbacks on `127.0.0.1`.
///
/// The listener can be exercised without an external OAuth provider: once listening, the page can open its own redirect
/// URI with a custom query string (or any client such as `curl` can issue a request). Events are logged to ``events``
/// for display on the page.
@Exposed("Web/BrowserWindow.js")
final class BrowserWindow: Window {
    /// Logged events in chronological order.
    @Tell var events: [String] = []
    /// Redirect URI of the currently active listener, or `nil` when idle.
    @Tell var redirectURI: String?

    /// Active task running the single-use listener, cancelled by ``cancelListening()``.
    private var waiting: Task<Void, Never>?

    /// HTML page hosting the controls and event log.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "browser", withExtension: "html")!)
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Browser",
            size: Size(width: 560, height: 640),
            position: .beside(window, .rightTop, spacing: 16)
        )
    }

    /// Appends a timestamped event, retaining only the most recent 200 entries.
    private func log(_ event: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        events.append("\(time)  \(event)")
        if events.count > 200 {
            events.removeFirst(events.count - 200)
        }
    }

    /// Clears the event log.
    @Invocable func clearEvents() {
        events = []
    }

    // MARK: Opening URLs

    /// Opens a URL with ``Desktop/openExternally(_:)``. Failures when no app handles the URL are written to SwiftDuet's
    /// log rather than this window's log.
    @Invocable func openExternally(_ text: String) {
        guard let url = URL(string: text), url.scheme != nil else {
            log("“\(text)” isn't a URL with a scheme")
            return
        }
        Desktop.shared.openExternally(url)
        log("openExternally(\(url.absoluteString))")
    }

    // MARK: The loopback redirect

    /// Starts a loopback listener on `path` and waits up to `timeout` seconds for a redirect.
    @Invocable func startListening(path: String, timeout: Double) {
        guard waiting == nil else {
            log("A listener already waits, at \(redirectURI ?? "")")
            return
        }
        waiting = Task {
            do {
                let listener = try LoopbackRedirectListener(path: path.isEmpty ? "/" : path)
                redirectURI = listener.redirectURI.absoluteString
                log("Listening at \(listener.redirectURI.absoluteString), for \(timeout.formatted()) s")
                let redirect = try await listener.waitForRedirect(
                    respondingWith: Self.browserPage,
                    timeout: timeout
                )
                log("waitForRedirect(respondingWith:timeout:) returned \(redirect.absoluteString)")
            }
            catch is CancellationError {
                log("The wait was cancelled")
            }
            catch let LoopbackRedirectError.socketFailed(function) {
                log("LoopbackRedirectListener(path:) threw socketFailed(\"\(function)\")")
            }
            catch {
                log("waitForRedirect(respondingWith:timeout:) threw \(error)")
            }
            // Waiting consumes the listener and closes its socket regardless of outcome.
            redirectURI = nil
            waiting = nil
        }
    }

    /// Opens the active listener's redirect URI with `query` in the system browser, simulating a provider callback.
    @Invocable func openRedirectURI(query: String) {
        guard let redirectURI, var components = URLComponents(string: redirectURI) else {
            log("No listener waits")
            return
        }
        components.percentEncodedQuery = query.isEmpty ? nil : query
        guard let url = components.url else {
            log("“\(query)” isn't a query")
            return
        }
        Desktop.shared.openExternally(url)
        log("openExternally(\(url.absoluteString))")
    }

    /// Cancels the active redirect wait task.
    @Invocable func cancelListening() {
        waiting?.cancel()
    }

    /// HTML page displayed in the browser tab once the listener captures the redirect.
    private static let browserPage = """
    <!doctype html>
    <meta charset="utf-8">
    <meta name="color-scheme" content="light dark">
    <title>SwiftDuet Lab</title>
    <p style="font: 15px system-ui, sans-serif">SwiftDuet Lab received the redirect. You can close this tab.</p>
    """
}
