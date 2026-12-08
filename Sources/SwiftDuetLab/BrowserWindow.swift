import Foundation
import LoopbackRedirect
import SwiftDuet

/// The window in which to try what a login in the browser needs: ``Desktop/openExternally(_:)``, which opens a URL in
/// the system's browser or another application, and the `LoopbackRedirect` module, which receives the browser's
/// redirect on 127.0.0.1.
///
/// The listener can be tried without a provider: once it listens, the page opens its redirect URI in the browser, with
/// a query of its own, as a provider's redirect would; or any other client, such as `curl`, can send it a request.
/// Everything that happens is added to ``events``, which the page shows.
@Exposed("Web/BrowserWindow.js")
final class BrowserWindow: Window {
    /// What happened, the latest last.
    @Tell var events: [String] = []
    /// The redirect URI of the listener that waits, or `nil` when none does.
    @Tell var redirectURI: String?

    /// The listener that waits for a redirect.
    private var listener: LoopbackRedirectListener?
    /// The task that waits for it, which ``cancelListening()`` cancels.
    private var waiting: Task<Void, Never>?

    /// The page with the controls and the events.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "browser", withExtension: "html")!)
    }

    /// Creates the window, beside another.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Browser",
            size: Size(width: 560, height: 640),
            position: .beside(window, .rightTop, spacing: 16)
        )
    }

    /// Adds an event, with the time, keeping the last 200.
    private func log(_ event: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        events.append("\(time)  \(event)")
        if events.count > 200 {
            events.removeFirst(events.count - 200)
        }
    }

    /// Empties the events.
    @Invocable func clearEvents() {
        events = []
    }

    // MARK: Opening URLs

    /// Opens a URL with ``Desktop/openExternally(_:)``. One that no application handles is logged to SwiftDuet's log,
    /// not here.
    @Invocable func openExternally(_ text: String) {
        guard let url = URL(string: text), url.scheme != nil else {
            log("“\(text)” isn't a URL with a scheme")
            return
        }
        Desktop.shared.openExternally(url)
        log("openExternally(\(url.absoluteString))")
    }

    // MARK: The loopback redirect

    /// Starts a listener with a path, and waits for its redirect for a number of seconds.
    @Invocable func startListening(path: String, timeout: Double) {
        guard listener == nil else {
            log("A listener already waits, at \(redirectURI ?? "")")
            return
        }
        let listener: LoopbackRedirectListener
        do {
            listener = try LoopbackRedirectListener(path: path.isEmpty ? "/" : path)
        }
        catch {
            log("LoopbackRedirectListener(path:) threw \(error)")
            return
        }
        self.listener = listener
        redirectURI = listener.redirectURI.absoluteString
        log("Listening at \(listener.redirectURI.absoluteString), for \(timeout.formatted()) s")

        waiting = Task {
            do {
                let redirect = try await listener.redirect(
                    respondingWith: Self.browserPage,
                    timeout: .milliseconds(Int(timeout * 1000))
                )
                log("redirect(respondingWith:timeout:) returned \(redirect.absoluteString)")
            }
            catch is CancellationError {
                log("The wait was cancelled")
            }
            catch {
                log("redirect(respondingWith:timeout:) threw \(error)")
            }
            // Releasing the listener closes its socket.
            self.listener = nil
            redirectURI = nil
            waiting = nil
        }
    }

    /// Opens the redirect URI of the listener that waits in the browser, with a query, as a provider's redirect would.
    @Invocable func openRedirectURI(query: String) {
        guard let listener,
              var components = URLComponents(url: listener.redirectURI, resolvingAgainstBaseURL: false) else {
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

    /// Cancels the task that waits for the redirect.
    @Invocable func cancelListening() {
        waiting?.cancel()
    }

    /// The page that the browser's tab shows once the listener has the redirect.
    private static let browserPage = """
    <!doctype html>
    <meta charset="utf-8">
    <meta name="color-scheme" content="light dark">
    <title>SwiftDuet Lab</title>
    <p style="font: 15px system-ui, sans-serif">SwiftDuet Lab received the redirect. You can close this tab.</p>
    """
}
