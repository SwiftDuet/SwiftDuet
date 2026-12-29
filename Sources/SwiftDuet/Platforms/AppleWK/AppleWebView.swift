import UniformTypeIdentifiers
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
    /// Holds `be.js` and the script message handler.
    private let contentController: WKUserContentController
    /// Custom URL scheme handler serving `be://be.localhost`.
    private let schemeHandler: SchemeHandler
    /// Receives bridge messages posted by JavaScript.
    private let messageHandler = ScriptMessageHandler()
    /// Navigation policy and trusted app origin for the current page (the only origin permitted to call into the
    /// backend).
    private var rules = NavigationPolicy.Rules(origin: .app)
    /// KVO observation notified when the webview's URL changes.
    private var locationObservation: NSKeyValueObservation?
    /// The opacity the window asks for (`0` to `1`), applied once the webview is no longer concealed.
    private var opacity = 1.0
    /// Whether the webview is concealed until WebKit draws its page, at first and again after its web process ends,
    /// because it draws a background, which is WebKit's white until then.
    private let concealsUntilDrawn: Bool
    /// Whether the webview is invisible until WebKit has drawn its page in a visible window, so that the window's
    /// background shows instead of WebKit's white.
    private var isConcealed: Bool
    /// Whether the page that the concealed webview waits for has finished loading, or failed to.
    private var hasLoadedPage = false
    /// Identifies the current concealment, so that the answer to a wait for a frame that began before the webview was
    /// concealed again is ignored.
    private var concealment = 0
    /// Whether the webview is waiting for WebKit to draw a frame, so that it waits only once at a time.
    private var isWaitingForFrame = false
    /// Whether the window or the popover that shows the webview has been shown, so that WebKit may draw the page.
    /// WebKit
    /// pauses animation frames while a window can't be seen, so a wait that begins after the window is hidden ends only
    /// once it's shown again.
    private var hasBeenShown = false
    /// Callback invoked to open an external URL in the system browser or mail client; assigned by the native window.
    var openExternally: (URL) -> Void = { _ in }

    /// Owner's type name for diagnostic log messages.
    private var ownerName: String {
        owner.logName
    }

    /// Creates the webview of `owner`, with the given initial size, drawing a background under the page or not,
    /// inspectable with Safari's Web Inspector or not, taking drags that carry files before WebKit or not, invisible
    /// until WebKit draws its page in a visible window or not, letting the click that activates the window reach the
    /// page or not, and
    /// sharing the web process of `peer` if it's given and WebKit can. Without a `peer`, it takes the webview
    /// prewarmed when the application launched, if it's still there.
    init(
        owner: Window,
        size: Size,
        drawsBackground: Bool,
        isInspectable: Bool,
        acceptsFileDrops: Bool,
        concealsUntilDrawn: Bool,
        acceptsFirstMouse: Bool,
        sharingProcessWith peer: AppleWebView?
    ) {
        self.owner = owner
        let parts = if let peer {
            WebViewParts {
                Self.shareProcess(of: $0, with: peer.webView, windowName: String(describing: type(of: owner)))
            }
        }
        else {
            WebViewParts.takeSpareOrMake()
        }
        contentController = parts.contentController
        schemeHandler = parts.schemeHandler
        schemeHandler.window = owner
        let webView = parts.webView
        webView.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        webView.acceptsFirstClick = acceptsFirstMouse
        webView.fileDropOwner = acceptsFileDrops ? owner : nil
        webView.hotkeyOwner = owner
        if #available(macOS 13.3, *) {
            webView.isInspectable = isInspectable
        }
        self.webView = webView
        self.concealsUntilDrawn = concealsUntilDrawn
        isConcealed = concealsUntilDrawn
        super.init()
        applyOpacity()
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

    /// Sets the webview's opacity (`0` to `1`), which shows once WebKit draws the page if the webview is concealed.
    func setOpacity(_ opacity: Double) {
        self.opacity = opacity
        applyOpacity()
    }

    /// The window or the popover that shows the webview was shown: a concealed webview whose page has loaded waits for
    /// WebKit to draw it there.
    func windowDidShow() {
        hasBeenShown = true
        revealWhenDrawn()
    }

    /// The page that a concealed webview waits for has finished loading, or failed to: it waits for WebKit to draw it,
    /// once its window has been shown.
    private func pageDidSettle() {
        hasLoadedPage = true
        revealWhenDrawn()
    }

    /// Reveals a concealed webview once WebKit has drawn a frame of its loaded page in a window that was shown.
    ///
    /// WebKit draws nothing in a window that isn't on the screen, so a page that has loaded may not have been drawn,
    /// and revealing it then shows WebKit's white until the first frame comes. In a world of its own, so that it
    /// touches nothing of the page's, a script waits for two animation frames: the second runs only after the first
    /// was handed to this process, and the answer comes after it, so the page and the webview appear together. WebKit
    /// pauses animation frames while the window can't be seen, so the webview waits until it can. If the script fails,
    /// the webview is revealed all the same, so that it never stays invisible; an answer that comes after the webview
    /// was concealed again is ignored.
    private func revealWhenDrawn() {
        guard isConcealed, hasLoadedPage, hasBeenShown, !isWaitingForFrame else {
            return
        }
        isWaitingForFrame = true
        let current = concealment
        webView.callAsyncJavaScript(
            "await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))",
            arguments: [:],
            in: nil,
            in: .defaultClient
        ) { [weak self] _ in
            guard let self, concealment == current else {
                return
            }
            isWaitingForFrame = false
            reveal()
        }
    }

    /// Makes the webview visible at its opacity if it was concealed until WebKit drew its page.
    private func reveal() {
        guard isConcealed else {
            return
        }
        isConcealed = false
        applyOpacity()
    }

    /// Conceals the webview again, if it conceals itself until drawn, until WebKit draws the page that loads next.
    private func concealAgain() {
        guard concealsUntilDrawn else {
            return
        }
        concealment += 1
        isConcealed = true
        hasLoadedPage = false
        isWaitingForFrame = false
        applyOpacity()
    }

    /// Gives the webview its opacity, or none while it is concealed.
    private func applyOpacity() {
        webView.alphaValue = isConcealed ? 0 : CGFloat(opacity)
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

    /// Channel script connecting `be.js` to WebKit's script message handler and ``deliver(_:)``. `postFiles` is `null`:
    /// ``PageWebView`` takes drags that carry files before the page.
    private static let channel = #"""
    const channel = window.webkit.messageHandlers.be;
    const postMessage = channel.postMessage.bind(channel);
    const postFiles = null;
    const connect = receive => {
      Object.defineProperty(window, "__swiftDuetReceive", { value: text => receive(JSON.parse(text)) });
    };
    """#

    /// Stops loading and clears delegates and message handlers so no callbacks arrive after teardown.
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

    /// Loads `page`, injecting the SwiftDuet bridge for `.local`/`.literal`/``ExternalPage`` sources (omitted for
    /// ``WebSitePage``).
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

    /// Measures a content size fitting the page via ``MeasureScript``, or completes with `nil` if measurement fails.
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

    /// Delivers a serialised bridge message to the page's `be.js` runtime.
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

    /// Forwards a bridge message from `WKWebView` if it originates from the main frame of the allowed page origin.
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
}

// MARK: - WKNavigationDelegate

extension AppleWebView: WKNavigationDelegate {
    /// Evaluates navigation actions against ``NavigationPolicy``, replying to WebKit before acting because an
    /// intercepted callback may immediately close the window.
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
        decision.apply(to: url, in: owner, openExternally: openExternally)
    }

    /// Informs the bridge that navigation began so outbound updates wait for the new page's `hello`.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        owner?.bridge?.navigationStarted()
    }

    /// Re-enables the bridge on the previous page after a provisional load fails, revealing a concealed webview once
    /// WebKit draws it and logging the error unless the load was cancelled.
    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        owner?.bridge?.navigationFailed()
        if (error as? URLError)?.code != .cancelled {
            pageDidSettle()
            SDLogger.swiftDuet.warning("\(ownerName): the page could not be loaded: \(error)")
        }
    }

    /// Reveals a concealed webview once WebKit draws it, and notifies the owning window when the main page finishes
    /// loading.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        pageDidSettle()
        owner?.pageDidLoad()
    }

    /// Reveals a concealed webview once WebKit draws it, and logs navigation failures occurring after loading started
    /// (excluding cancellations).
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        if (error as? URLError)?.code != .cancelled {
            pageDidSettle()
            SDLogger.swiftDuet.warning("\(ownerName): the page failed to load: \(error)")
        }
    }

    /// Logs WebKit content process termination, conceals the webview again until the page that loads next is drawn,
    /// and lets the owning window recover.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        SDLogger.swiftDuet.error("\(ownerName): the webview's content process terminated")
        concealAgain()
        owner?.contentProcessDidEnd()
    }
}

// MARK: - WKUIDelegate

extension AppleWebView: WKUIDelegate {
    /// Prevents `target="_blank"` and `window.open()` from spawning new webviews (windows are managed in Swift) and
    /// routes the URL through ``NavigationPolicy``.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            NavigationPolicy.decide(url, target: .newWindow, rules: rules)
                .apply(to: url, in: owner, openExternally: openExternally)
        }
        return nil
    }

    /// Presents a native file picker for `<input type="file">`, accepting all file types because WebKit does not expose
    /// the element's `accept` attribute.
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

/// Receives page bridge messages via a weak back-reference to avoid a retain cycle with `WKUserContentController`.
@MainActor
private final class ScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: AppleWebView?

    /// Forwards an incoming script message to the webview wrapper.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.receive(message)
    }
}

// MARK: - PageWebView

/// `WKWebView` subclass that optionally allows click-through activation, intercepts menu-first shortcuts before the
/// page handles them, and takes drags that carry files before WebKit in a window that accepts file drops.
final class PageWebView: WKWebView {
    /// Whether the click that activates an inactive window should also be delivered to the web page.
    var acceptsFirstClick = false
    /// The window that receives the files dropped on the page, or `nil` if it doesn't accept file drops, so that WebKit
    /// handles every drag.
    weak var fileDropOwner: Window?
    /// The window whose hotkeys are taken before the page sees the keys.
    weak var hotkeyOwner: Window?
    /// Whether this view, not WebKit, handles the current drag, which carries files or an image, from its entrance to
    /// its end.
    private var isTakingFileDrag = false

    /// Takes a drag from another application that carries files or an image, in a window that accepts file drops, and
    /// tells the page where it is; passes any other drag to WebKit, such as one of the page's own elements.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let pasteboard = sender.draggingPasteboard
        isTakingFileDrag = fileDropOwner != nil && sender.draggingSource == nil
            && (Self.carriesFiles(pasteboard) || Self.image(in: pasteboard) != nil)
        guard isTakingFileDrag else {
            return super.draggingEntered(sender)
        }
        return moveFileDrag(sender)
    }

    /// Tells the page where a drag that carries files is, or passes any other drag to WebKit.
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isTakingFileDrag else {
            return super.draggingUpdated(sender)
        }
        return moveFileDrag(sender)
    }

    /// Tells the page that a drag that carries files left, or passes any other drag to WebKit.
    override func draggingExited(_ sender: any NSDraggingInfo?) {
        guard isTakingFileDrag else {
            super.draggingExited(sender)
            return
        }
        isTakingFileDrag = false
        fileDropOwner?.fileDragMoved(to: nil)
    }

    /// Accepts the drop of a drag that carries files, or lets WebKit decide for any other drag.
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTakingFileDrag || super.prepareForDragOperation(sender)
    }

    /// Gives the files, or else the image, of a drag that carries them to the window, which asks the page for the drop
    /// zone where they were dropped, or passes any other drag to WebKit.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isTakingFileDrag else {
            return super.performDragOperation(sender)
        }
        let pasteboard = sender.draggingPasteboard
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let dropped: Dropped
        if let urls, !urls.isEmpty {
            dropped = .files(urls)
        }
        else if let image = Self.image(in: pasteboard), let data = image.item.data(forType: image.type) {
            dropped = .image(data, type: image.mimeType)
        }
        else {
            return false
        }
        return fileDropOwner?.dropped(dropped, at: pagePoint(of: sender)) ?? false
    }

    /// Ends a drag that carries files, or passes the end of any other drag to WebKit.
    override func concludeDragOperation(_ sender: any NSDraggingInfo?) {
        guard isTakingFileDrag else {
            super.concludeDragOperation(sender)
            return
        }
        isTakingFileDrag = false
    }

    /// Returns whether `pasteboard` carries file URLs.
    private static func carriesFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    /// Returns the first type of the first item of `pasteboard` that is an image with a MIME type, such as
    /// `org.webmproject.webp` or `public.tiff` from Safari, in the order the other application gives them, with the
    /// item and the MIME type, or `nil` if there's none.
    private static func image(in pasteboard: NSPasteboard)
    -> (item: NSPasteboardItem, type: NSPasteboard.PasteboardType, mimeType: String)? {
        guard let item = pasteboard.pasteboardItems?.first else {
            return nil
        }
        for type in item.types {
            if let uniformType = UTType(type.rawValue), uniformType.conforms(to: .image),
               let mimeType = uniformType.preferredMIMEType {
                return (item, type, mimeType)
            }
        }
        return nil
    }

    /// Tells the page where a drag that carries files is, and returns the copy operation if the page can take them.
    private func moveFileDrag(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDropOwner?.fileDragMoved(to: pagePoint(of: sender)) == true ? .copy : []
    }

    /// The drag's location in the page's CSS pixels, from the view's top-left corner.
    private func pagePoint(of sender: any NSDraggingInfo) -> Point {
        let point = convert(sender.draggingLocation, from: nil)
        return Point(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }

    /// Allows the initial activating click to reach the page when ``acceptsFirstClick`` is `true`.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        acceptsFirstClick || super.acceptsFirstMouse(for: event)
    }

    /// Intercepts shortcuts belonging to application items or non-editing standard menu items, and then the window's
    /// hotkeys, before the page receives them (WebKit would otherwise dispatch to the page first, unlike WebView2, so
    /// this keeps platforms consistent).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Desktop.shared.platform.performShortcutFirst(event) || performHotkey(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Runs the window's hotkeys whose keys AppKit doesn't take for key equivalents, such as those with only Option,
    /// before the page receives them.
    override func keyDown(with event: NSEvent) {
        if !performHotkey(event) {
            super.keyDown(with: event)
        }
    }

    /// Runs the hotkey of the window that `event` presses, if it has one.
    ///
    /// - Returns: `true` if a hotkey ran.
    private func performHotkey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let hotkey = hotkeyOwner?.resolvedHotkeys.hotkeys.first(where: { $0.shortcut.isPressed(by: event) }) else {
            return false
        }
        hotkey.action()
        return true
    }
}
