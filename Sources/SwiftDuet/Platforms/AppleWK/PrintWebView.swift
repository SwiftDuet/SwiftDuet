import WebKit

// MARK: - PrintWebView

/// Hidden WebKit webview used to render and print a web page on Apple platforms.
///
/// Pages are served via a dedicated ``SchemeHandler`` without injecting `be.js` or the bridge, and navigation to
/// external pages is blocked.
@MainActor
final class PrintWebView: NSObject {
    /// Hidden `WKWebView` instance used strictly for printing.
    let webView: WKWebView
    /// Scheme handler serving `be://be.localhost` for this print job.
    private let schemeHandler: SchemeHandler
    /// Source specification for the page being printed.
    private let source: PageSource
    /// Owning window class name, used in warning logs.
    private let windowName: String
    /// Completion callback invoked once loading succeeds or fails; `nil` before loading starts and after completion.
    private var completion: (@MainActor (Bool) -> Void)?

    /// Creates a hidden print webview for `source` sized to `size`, optionally printing backgrounds (supported on macOS
    /// 13.3+; earlier versions use WebKit's default).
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

    /// Begins loading the page and invokes `completion` once with whether loading succeeded.
    func load(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
        webView.load(URLRequest(url: source.url))
    }

    /// Cancels loading and clears delegates so no further callbacks fire.
    func tearDown() {
        completion = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        schemeHandler.cancelAll()
    }

    /// Invokes the completion callback on first call and clears it afterwards.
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

    /// Notifies completion that the page loaded and is ready to print.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        end(loaded: true)
    }

    /// Handles provisional navigation failures before content begins loading.
    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        SDLogger.swiftDuet.warning("\(windowName): the page to print could not be loaded: \(error)")
        end(loaded: false)
    }

    /// Handles navigation failures occurring after loading started.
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
