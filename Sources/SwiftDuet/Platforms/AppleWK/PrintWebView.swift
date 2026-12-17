import WebKit

// MARK: - PrintWebView

/// A hidden WebKit webview that loads a page to print it, on Apple platforms.
///
/// The page is served as its window's would be, through a ``SchemeHandler`` of its own, but has neither `be.js` nor the
/// bridge, and can't go to another page.
@MainActor
final class PrintWebView: NSObject {
    /// WebKit's view, which is never shown.
    let webView: WKWebView
    /// Serves `be://be.localhost`.
    private let schemeHandler: SchemeHandler
    /// What the page is loaded from.
    private let source: PageSource
    /// The name of the window that prints, for log messages.
    private let windowName: String
    /// What to call when the page has loaded, or failed to; `nil` before it starts and after it ended.
    private var completion: (@MainActor (Bool) -> Void)?

    /// Creates the webview that prints `source` for `owner`, with the given size, printing the page's backgrounds or
    /// not; before macOS 13.3, which has no setting for them, as WebKit does by default.
    init(source: PageSource, owner: Window, size: CGSize, printsBackgrounds: Bool) {
        self.source = source
        windowName = String(describing: type(of: owner))
        schemeHandler = SchemeHandler(window: owner)
        schemeHandler.content = source.content
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: Origin.app.scheme)
        if #available(macOS 13.3, *) {
            configuration.preferences.shouldPrintBackgrounds = printsBackgrounds
        }
        webView = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    /// Loads the page, and calls `completion`, once, with whether it loaded.
    func load(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
        webView.load(URLRequest(url: source.url))
    }

    /// Stops loading and disconnects everything, so nothing reaches the dialog afterwards.
    func tearDown() {
        completion = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        schemeHandler.cancelAll()
    }

    /// Passes on whether the page loaded, the first time it's called.
    private func end(loaded: Bool) {
        let completion = completion
        self.completion = nil
        completion?(loaded)
    }
}

// MARK: - PrintWebView + WKNavigationDelegate

extension PrintWebView: WKNavigationDelegate {
    /// Allows the page and its frames within its origin, as the other platforms do, so that a page whose address WebKit
    /// completes, such as with a `/` after the host, or that redirects within its origin, is printed; anything else is
    /// ignored, with a warning.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        guard navigationAction.targetFrame != nil, Origin(url) == source.origin else {
            SDLogger.swiftDuet.warning("\(windowName): a page to print can't go to \(url)")
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    /// The page is ready to print.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        end(loaded: true)
    }

    /// The page couldn't be loaded.
    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        SDLogger.swiftDuet.warning("\(windowName): the page to print could not be loaded: \(error)")
        end(loaded: false)
    }

    /// The page failed to load after it started.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        SDLogger.swiftDuet.warning("\(windowName): the page to print failed to load: \(error)")
        end(loaded: false)
    }

    /// The page's process ended.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        SDLogger.swiftDuet.warning("\(windowName): the content process of the page to print terminated")
        end(loaded: false)
    }
}
