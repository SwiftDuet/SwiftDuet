import WebKit

// MARK: - AppleWebView

/// The WebKit webview of an attached ``Window``, on Apple platforms.
///
/// It serves the page through ``SchemeHandler``, injects `be.js`, carries the bridge's messages, applies the navigation
/// policy, and tells the window when its page loads and where it is. The platform's window shows ``webView``.
@MainActor
final class AppleWebView: NSObject {
    /// The window whose page this webview shows.
    private weak var owner: Window?
    /// WebKit's view, which the platform's window shows.
    let webView: WKWebView
    /// Holds `be.js` and the handler of the page's messages.
    private let contentController = WKUserContentController()
    /// Serves `be://be.localhost`.
    private let schemeHandler: SchemeHandler
    /// Receives the page's messages.
    private let messageHandler = ScriptMessageHandler()
    /// What the current page's navigations may do, and its origin, the only one allowed to talk to the backend.
    private var rules = NavigationPolicy.Rules(origin: .app)
    /// Tells the window when the address of its page changes.
    private var locationObservation: NSKeyValueObservation?
    /// Opens a URL in the system's browser or mail client; set by the platform's window.
    var openExternally: (URL) -> Void = { _ in }

    /// The owner's class name, for log messages.
    private var ownerName: String {
        owner.map { String(describing: type(of: $0)) } ?? "Window"
    }

    /// Creates the webview of `owner`, with the given initial size, drawing a background under the page or not, letting
    /// the click that activates the window reach the page or not, and sharing the web process of `peer` if it's given
    /// and WebKit can.
    init(
        owner: Window,
        size: Size,
        drawsBackground: Bool,
        acceptsFirstMouse: Bool,
        sharingProcessWith peer: AppleWebView?
    ) {
        self.owner = owner
        schemeHandler = SchemeHandler(window: owner)
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: Origin.app.scheme)
        if let peer {
            Self.shareProcess(of: configuration, with: peer.webView, windowName: String(describing: type(of: owner)))
        }
        let webView = PageWebView(
            frame: CGRect(x: 0, y: 0, width: size.width, height: size.height),
            configuration: configuration
        )
        webView.acceptsFirstClick = acceptsFirstMouse
        self.webView = webView
        super.init()
        messageHandler.target = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        locationObservation = webView.observe(\.url) { [weak self] webView, _ in
            MainActor.assumeIsolated {
                self?.owner?.locationDidChange(to: webView.url)
            }
        }
        if !drawsBackground {
            stopDrawingBackground()
        }
    }

    /// Lets what is behind the webview show wherever the page doesn't paint.
    ///
    /// WebKit has no public interface for this on macOS. With the `ApplePrivateAPIs` trait, key-value coding reaches
    /// WebKit's `_setDrawsBackground:`, as in other frameworks; if a future WebKit drops it, a warning is logged and
    /// the page stays opaque. Without the trait, none of that is compiled: the page stays opaque, with a warning in
    /// debug builds.
    private func stopDrawingBackground() {
        #if ApplePrivateAPIs
            guard webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) else {
                SDLogger.swiftDuet.warning(
                    "\(ownerName): this version of WebKit can't stop the webview from drawing its background"
                )
                return
            }
            webView.setValue(false, forKey: "drawsBackground")
            webView.underPageBackgroundColor = .clear
        #elseif DEBUG
            SDLogger.swiftDuet.warning(
                "\(ownerName): the webview keeps its background, because only a private API of Apple's can remove it: "
                    + "enable SwiftDuet's ApplePrivateAPIs trait to use it, outside the App Store"
            )
        #endif
    }

    /// Has the webview made with `configuration` share the web process of `related`.
    ///
    /// WebKit has no public interface for this on macOS. With the `ApplePrivateAPIs` trait, key-value coding reaches
    /// the configuration's `_setRelatedWebView:`, with which WebKit makes the webview that `window.open` asks for; if a
    /// future WebKit drops it, a warning is logged and the page has a process of its own. Without the trait, none of
    /// that is compiled: the page has a process of its own, with a warning in debug builds.
    private static func shareProcess(
        of configuration: WKWebViewConfiguration,
        with related: WKWebView,
        windowName: String
    ) {
        #if ApplePrivateAPIs
            guard configuration.responds(to: NSSelectorFromString("_setRelatedWebView:")) else {
                SDLogger.swiftDuet.warning(
                    "\(windowName): this version of WebKit can't share a web process between webviews, so the page has "
                        + "one of its own"
                )
                return
            }
            configuration.setValue(related, forKey: "relatedWebView")
        #elseif DEBUG
            SDLogger.swiftDuet.warning(
                "\(windowName): the page has a web process of its own, because only a private API of Apple's can share "
                    + "one: enable SwiftDuet's ApplePrivateAPIs trait to use it, outside the App Store"
            )
        #endif
    }

    /// How `be.js` sends messages to WebKit's handler and receives those of ``deliver(_:)``.
    private static let channel = #"""
    const channel = window.webkit.messageHandlers.be;
    const postMessage = channel.postMessage.bind(channel);
    const connect = receive => {
      Object.defineProperty(window, "__swiftDuetReceive", { value: text => receive(JSON.parse(text)) });
    };
    """#

    /// Stops loading and disconnects everything, so nothing reaches the window afterwards.
    func tearDown() {
        locationObservation?.invalidate()
        locationObservation = nil
        webView.stopLoading()
        schemeHandler.cancelAll()
        contentController.removeAllUserScripts()
        contentController.removeAllScriptMessageHandlers()
        messageHandler.target = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    // MARK: Page

    /// Loads a page, with the bridge for its origin: SwiftDuet's own, or that of an ``ExternalPage``. A
    /// ``WebSitePage`` has none.
    func load(_ page: any Page) {
        guard let owner else {
            return
        }
        owner.bridge = nil
        contentController.removeAllUserScripts()
        contentController.removeAllScriptMessageHandlers()

        guard let source = PageSource(page, windowName: ownerName) else {
            return
        }
        rules = source.rules
        schemeHandler.content = source.content
        if source.hasBridge {
            contentController.addUserScript(WKUserScript(
                source: BeScript.source(channel: Self.channel),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
            contentController.add(messageHandler, contentWorld: .page, name: "be")
            owner.bridge = Bridge(window: owner) { [weak self] message in
                self?.deliver(message)
            }
        }
        webView.load(URLRequest(url: source.url))
    }

    /// Measures the size of the content area that fits the page, with ``MeasureScript``. The result is `nil` if the
    /// page can't be measured.
    func measurePage(minimum: Size, maximum: Size, completion: @escaping @MainActor (Size?) -> Void) {
        webView.callAsyncJavaScript(
            MeasureScript.body,
            arguments: ["minimumWidth": minimum.width, "maximumWidth": maximum.width],
            in: nil,
            in: .page
        ) { result in
            guard case let .success(value) = result, let numbers = value as? [Double] else {
                completion(nil)
                return
            }
            completion(MeasureScript.size(from: numbers, minimum: minimum, maximum: maximum))
        }
    }

    /// Sends a message to the page's `be.js`.
    private func deliver(_ message: String) {
        webView.callAsyncJavaScript(
            "__swiftDuetReceive(message)",
            arguments: ["message": message],
            in: nil,
            in: .page
        ) { result in
            if case let .failure(error) = result {
                SDLogger.swiftDuet.debug("A message could not be delivered to the page: \(error)")
            }
        }
    }

    /// Passes a message from the page to the bridge, if it comes from the main frame of the page's origin.
    fileprivate func receive(_ message: WKScriptMessage) {
        let frame = message.frameInfo
        let frameOrigin = Origin(
            scheme: frame.securityOrigin.protocol,
            host: frame.securityOrigin.host,
            port: frame.securityOrigin.port == 0 ? nil : frame.securityOrigin.port
        )
        guard frame.isMainFrame, frameOrigin == rules.origin, let bridge = owner?.bridge else {
            let place = frame.isMainFrame ? "the main frame" : "a frame"
            SDLogger.swiftDuet.warning("\(ownerName): ignored a message to the backend from \(place) of \(frameOrigin)")
            return
        }
        if let text = message.body as? String {
            bridge.receive(text)
        }
        else {
            bridge.receiveInvalidBody(String(describing: message.body))
        }
    }

    // MARK: Navigation

    /// Carries out a navigation decision: opens the URL in the system, gives it to the window if it reached the page's
    /// callback, or logs why it was ignored.
    private func apply(_ decision: NavigationPolicy.Decision, to url: URL) {
        switch decision {
        case .allow:
            break
        case .openExternally:
            openExternally(url)
        case let .ignore(reason):
            SDLogger.swiftDuet.warning("\(ownerName): \(reason)")
        case .intercept:
            owner?.callbackReached(url)
        }
    }
}

// MARK: - WKNavigationDelegate

extension AppleWebView: WKNavigationDelegate {
    /// Decides a navigation by ``NavigationPolicy``. The decision is given to WebKit before it's carried out, because
    /// the window may close when its callback is reached.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let target: NavigationPolicy.Target =
            switch navigationAction.targetFrame?.isMainFrame {
            case true?: .mainFrame
            case false?: .subframe
            case nil: .newWindow
            }
        let decision = NavigationPolicy.decide(url, target: target, rules: rules)
        decisionHandler(decision == .allow ? .allow : .cancel)
        apply(decision, to: url)
    }

    /// Tells the bridge that a new page is loading, so changes wait for its `hello`.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        owner?.bridge?.navigationStarted()
    }

    /// Restores the bridge to the page that stays, and logs real failures.
    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        owner?.bridge?.navigationFailed()
        if (error as? URLError)?.code != .cancelled {
            SDLogger.swiftDuet.warning("\(ownerName): the page could not be loaded: \(error)")
        }
    }

    /// Tells the window that its page has finished loading.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        owner?.pageDidLoad()
    }

    /// Logs a page that failed to load after it started.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        if (error as? URLError)?.code != .cancelled {
            SDLogger.swiftDuet.warning("\(ownerName): the page failed to load: \(error)")
        }
    }

    /// Logs that the page's process ended, and has the window load its page again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        SDLogger.swiftDuet.error("\(ownerName): the webview's content process terminated")
        owner?.contentProcessDidEnd()
    }
}

// MARK: - WKUIDelegate

extension AppleWebView: WKUIDelegate {
    /// `target="_blank"` and `window.open` never create a webview: windows are created in Swift.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            apply(NavigationPolicy.decide(url, target: .newWindow, rules: rules), to: url)
        }
        return nil
    }

    /// Shows the system's dialog for an `<input type="file">`, which WebKit leaves to the application on macOS.
    ///
    /// WebKit doesn't say publicly which types the input's `accept` attribute asks for, so the dialog accepts any.
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        Task {
            let urls = await owner?.chooseFilesForPage(
                allowsMultiple: parameters.allowsMultipleSelection,
                allowsDirectories: parameters.allowsDirectories
            ) ?? []
            completionHandler(urls.isEmpty ? nil : urls)
        }
    }
}

// MARK: - ScriptMessageHandler

/// Receives the page's messages. `WKUserContentController` holds it strongly, so it holds the webview weakly.
@MainActor
private final class ScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: AppleWebView?

    /// Passes a message from the page to the webview.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.receive(message)
    }
}

// MARK: - PageWebView

/// The `WKWebView` of an ``AppleWebView``, which can let the click that activates an inactive window reach the page,
/// and which leaves to the menu bar the shortcuts that reach it before the page.
final class PageWebView: WKWebView {
    /// Whether the click that activates the window also reaches the page.
    var acceptsFirstClick = false

    /// Lets the click that activates the window reach the page too, when ``acceptsFirstClick`` is set.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        acceptsFirstClick || super.acceptsFirstMouse(for: event)
    }

    /// Chooses the menu item whose shortcut the event is, before the page receives it, if it's an item of the
    /// application's or a standard item that doesn't edit the page. WebKit would give the page the key first, as
    /// WebView2 can't, so the order is the same on every platform.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Desktop.shared.platform.performShortcutFirst(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
