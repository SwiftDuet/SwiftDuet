import WebKit

// MARK: - WebViewParts

/// A WebKit webview and the objects that its configuration needed when it was made, before they belong to a window.
///
/// WebKit copies the configuration when it makes the webview, so the scheme handler and the content controller can't be
/// replaced afterwards. ``AppleWebView`` gives them its window.
@MainActor
struct WebViewParts {
    /// The parts made by ``prewarm(keepingFor:)`` that no window has taken yet.
    private(set) static var spare: WebViewParts?

    /// Holds `be.js` and the script message handler, once a page is loaded.
    let contentController = WKUserContentController()
    /// Serves `be://be.localhost`, once it has a window.
    let schemeHandler = SchemeHandler()
    /// WebKit's view.
    let webView: PageWebView

    /// Makes a webview, after `configure` changes its configuration.
    init(configure: (WKWebViewConfiguration) -> Void = { _ in }) {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: Origin.app.scheme)
        configure(configuration)
        webView = PageWebView(frame: .zero, configuration: configuration)
    }

    /// Starts the webview's web process before a page is loaded.
    ///
    /// WebKit starts a web process only when a webview first needs it. A script that does nothing needs it, and, unlike
    /// loading `about:blank`, isn't a navigation: it leaves nothing in the page's history, and no event of it can reach
    /// the window that takes the webview.
    func startWebProcess() {
        webView.evaluateJavaScript("0") { _, _ in }
    }

    /// Makes the spare webview and starts its web process, unless there's already one that no window has taken.
    ///
    /// If no window takes it within `seconds`, it's released, so that an application that opens no window when it
    /// launches, such as one that lives in the menu bar, doesn't keep a web process.
    static func prewarm(keepingFor seconds: TimeInterval = 10) {
        guard spare == nil else {
            return
        }
        let parts = WebViewParts()
        parts.startWebProcess()
        spare = parts
        Task { [weak webView = parts.webView] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if let webView, spare?.webView === webView {
                spare = nil
            }
        }
    }

    /// Returns the spare webview, which is then no longer spare, or a new one if there's none.
    static func takeSpareOrMake() -> WebViewParts {
        spare.take() ?? WebViewParts()
    }
}
