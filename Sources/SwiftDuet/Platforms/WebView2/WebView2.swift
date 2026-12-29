import Foundation
import Synchronization
import WindowsLayer

// MARK: - WebView2

/// The WebView2 webview backing an attached ``Window`` on Windows.
///
/// Serves the page, injects `be.js`, forwards bridge messages, enforces the navigation policy, and notifies the owning
/// ``Window`` of page loads and URL changes. Fills the content area of the platform window.
@MainActor
final class WebView2: LayerWebViewOwner {
    /// Tracks an in-progress main-frame navigation.
    private struct Navigation {
        /// WebView2 navigation identifier.
        let id: UInt64
        /// Whether this navigation targets a fragment on the current URL (in-page anchor scroll versus a reload/new
        /// document).
        let mayStayInPage: Bool
        /// Whether `ContentLoading` fired for a new document.
        var hasDocument = false
        /// Whether the loaded content is WebView2's built-in error page.
        var isErrorPage = false
    }

    /// Thread-safe navigation policy cache consulted synchronously on the windows thread. WebView2 blocks on
    /// `NavigationStarting` and cannot wait for the main actor, so disallowed navigations are cancelled there and
    /// handled asynchronously on the main actor afterwards.
    private final class Gate: Sendable {
        /// Current page's navigation rules, or `nil` when no page is loaded.
        private let rules = Mutex<NavigationPolicy.Rules?>(nil)

        /// Updates the active navigation rules.
        func set(_ rules: NavigationPolicy.Rules?) {
            self.rules.withLock { $0 = rules }
        }

        /// Returns whether main-frame navigation to `url` is permitted.
        func allows(_ url: String) -> Bool {
            guard let rules = rules.withLock({ $0 }), let url = URL(string: url) else {
                return false
            }
            return NavigationPolicy.decide(url, target: .mainFrame, rules: rules) == .allow
        }
    }

    /// User data directory for WebView2 storage (cookies, local storage), placed under the application support folder
    /// named after the executable. Tests may override this before creating the first webview.
    static var dataFolder: URL = {
        let manager = FileManager.default
        let data = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.temporaryDirectory
        let executable = Bundle.main.executableURL?.deletingPathExtension().lastPathComponent ?? "SwiftDuet"
        return data.appending(path: executable).appending(path: "WebView2")
    }()

    /// Whether the WebView2 runtime failure prompt has already been shown for this process.
    private static var hasFailed = false

    /// `COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED`: the render process exited while the browser process
    /// remains alive, allowing the page to reload.
    private static let renderProcessExited = 1

    /// Owning window.
    private weak var owner: Window?
    /// Whether `be.js` sends the files dropped on the page's drop zones to Swift.
    private let acceptsFileDrops: Bool
    /// Underlying `WLWebView` pointer, or `nil` if creation failed or torn down.
    private(set) var layerView: OpaquePointer?
    /// Sequence number of the most recently loaded page, used to discard stale events from earlier pages.
    private(set) var page: UInt64 = 0
    /// Synchronous navigation policy checked on the windows thread.
    private let gate = Gate()
    /// Resolved page source.
    private var source: PageSource?
    /// Currently active main-frame navigation.
    private var navigation: Navigation?
    /// Handles intercepted requests to SwiftDuet's origin.
    private let requests = PageRequests()

    /// Callback to open a URL in the system browser or mail client, set by `NativeWindow`.
    var openExternally: (URL) -> Void = { _ in }

    /// Owning window class name for log messages.
    private var ownerName: String {
        owner.logName
    }

    /// Creates the WebView2 instance inside `window` (`WLWindow`), optionally painting an opaque background, in
    /// `backgroundColor` if it's given, letting the user open the developer tools or not, and sending the files dropped
    /// on the page's drop zones to Swift or not.
    init(
        owner: Window,
        window: OpaquePointer,
        drawsBackground: Bool,
        backgroundColor: Color?,
        isInspectable: Bool,
        acceptsFileDrops: Bool
    ) {
        self.owner = owner
        self.acceptsFileDrops = acceptsFileDrops
        let gate = gate
        layerView = createLayerView(
            in: window,
            drawsBackground: drawsBackground,
            backgroundColor: backgroundColor,
            isInspectable: isInspectable
        ) {
            gate.allows($0)
        }
    }

    /// Starts WebView2 and makes a webview that the next window takes, so that its page is ready sooner.
    ///
    /// If no window takes it within `seconds`, it's closed, so that an application that opens no window when it
    /// launches, such as one that lives in the notification area, doesn't keep WebView2's processes.
    static func prewarm(keepingFor seconds: TimeInterval = 10) {
        dataFolder.windowsPath.withUTF16Text { WLWebViewPrewarm($0) }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            WLWebViewReleaseSpare()
        }
    }

    /// Handles an event from the `WLWebView`.
    func receive(_ event: LayerWebViewEvent) {
        switch event {
        case let .failed(error):
            fail(error)
        case let .navigationStarting(id, url, current, isAllowed):
            navigationStarting(id, to: url, from: current, isAllowed: isAllowed)
        case let .contentLoading(id, isErrorPage):
            contentLoading(id, isErrorPage: isErrorPage)
        case let .navigationCompleted(id, isSuccess, isCancelled, code):
            navigationCompleted(id, isExpected: isSuccess || isCancelled, code: code)
        case let .newWindowRequested(url):
            newWindowRequested(url)
        case let .messageReceived(message, sender, files):
            messageReceived(message, from: sender, files: files)
        case let .resourceRequested(request):
            resourceRequested(request)
        case let .processFailed(code, isPageLost):
            processFailed(code, isPageLost: isPageLost)
        case let .sourceChanged(url):
            owner?.locationDidChange(to: url.flatMap { URL(string: $0) })
        }
    }

    /// Logs WebView2 initialisation failure and, if the app is running, prompts the user once and terminates.
    private func fail(_ error: WindowsError) {
        let problem: String
        var help: URL?
        if error.isFileNotFound {
            problem = "The Microsoft Edge WebView2 Runtime isn't installed"
            help = URL(string: "https://developer.microsoft.com/microsoft-edge/webview2/")
        }
        else {
            problem = "The Microsoft Edge WebView2 Runtime can't be used: \(error)"
        }
        SDLogger.swiftDuet.error("\(ownerName): \(problem), so no page can be shown")
        guard Desktop.shared.isRunning, !Self.hasFailed else {
            return
        }
        Self.hasFailed = true
        Desktop.shared.platform.fail(
            "\(problem). This application needs it to show its windows."
                + (help == nil ? "" : "\n\nOpen the page where it can be installed?"),
            help: help
        )
    }

    // MARK: Page

    /// Channel script bridging `be.js` to `window.chrome.webview`. WebView2 injects document-start scripts into every
    /// frame, so subframes bail out immediately. In a window that accepts file drops, `postFiles` sends a `drop`
    /// message with the dropped `File` objects, whose paths the layer reads; a runtime without
    /// `postMessageWithAdditionalObjects`, or one that refuses the files, sends it alone, and the bridge asks the page
    /// for the bytes of every file.
    private static func channel(acceptsFileDrops: Bool) -> String {
        #"""
        if (window.top !== window) return;
        const channel = window.chrome.webview;
        const postMessage = channel.postMessage.bind(channel);
        const connect = receive => {
          channel.addEventListener("message", event => receive(event.data));
        };
        """# + "\n" + (acceptsFileDrops ? #"""
        const postFiles = (text, files) => {
          if (typeof channel.postMessageWithAdditionalObjects === "function") {
            try {
              channel.postMessageWithAdditionalObjects(text, files);
              return;
            } catch (error) {
              console.warn("SwiftDuet: the dropped files were sent without their paths:", error);
            }
          }
          postMessage(text);
        };
        """# : "const postFiles = null;")
    }

    /// Loads `page`, configuring the bridge for local/external origins (``WebSitePage`` has no bridge).
    func load(_ page: any Page) {
        requests.cancelAll()
        guard let owner else {
            return
        }
        owner.bridge = nil
        navigation = nil
        source = PageSource(page, windowName: ownerName)
        gate.set(source?.rules)
        guard let source else {
            // No page loads, but what the last one still sends is no longer the window's page's.
            self.page += 1
            return
        }
        guard source.hasBridge else {
            load(source.url, script: nil)
            return
        }
        owner.bridge = Bridge(window: owner) { [weak self] message in
            if let view = self?.layerView {
                message.withUTF16Text { WLWebViewPostMessage(view, $0) }
            }
        }
        load(source.url, script: BeScript.source(channel: Self.channel(acceptsFileDrops: acceptsFileDrops)))
    }

    /// Loads `url` in the webview, optionally injecting `script` at document creation across all frames.
    private func load(_ url: URL, script: String?) {
        guard let layerView else {
            return
        }
        page += 1
        let memory = LayerMemory()
        withExtendedLifetime(memory) {
            WLWebViewLoad(layerView, memory.text(url.absoluteString), memory.text(script), page)
        }
    }

    /// Hides the webview, showing the window's background in its place, or shows it again.
    func setHidden(_ isHidden: Bool) {
        if let layerView {
            WLWebViewSetHidden(layerView, isHidden)
        }
    }

    /// Triggers an editing command as if the user pressed its key shortcut; the page sees the key event first and may
    /// prevent the default command.
    func performEdit(_ command: WLEditCommand) {
        if let layerView {
            WLWebViewPerformEdit(layerView, command)
        }
    }

    /// Executes `script` in the page and calls `completion` once with the JSON result, or `nil` on failure.
    func execute(_ script: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        let answer = Completion(completion)
        guard let layerView else {
            answer.finish(with: nil)
            return
        }
        script.withUTF16Text { WLWebViewExecuteScript(layerView, $0, finishScript, answer.context) }
    }

    /// Measures the content size that fits the page using ``MeasureScript``, passing `nil` if measurement fails.
    func measurePage(minimum: Size, maximum: Size, completion: @escaping @MainActor (Size?) -> Void) {
        let script = "((minimumWidth, maximumWidth) => {\n" + MeasureScript.body
            + "\n})(\(minimum.width), \(maximum.width))"
        execute(script) { json in
            completion(MeasureScript.size(fromJSON: json, minimum: minimum, maximum: maximum))
        }
    }

    /// Forwards a message from JavaScript, with the paths of the files that came with it, to the bridge if its sender
    /// matches the loaded page's origin.
    private func messageReceived(_ message: LayerWebViewEvent.Message, from sender: String?, files: [URL?]) {
        let sender = sender.flatMap { URL(string: $0) }.flatMap { Origin($0) }
        guard let sender, sender == source?.origin, let bridge = owner?.bridge else {
            let name = sender.map { String(describing: $0) } ?? "an unknown origin"
            SDLogger.swiftDuet.warning("\(ownerName): ignored a message to the backend from the main frame of \(name)")
            return
        }
        switch message {
        case let .text(text): bridge.receive(text, files: files)
        case let .json(json): bridge.receiveInvalidBody(json)
        }
    }

    /// Answers a request to SwiftDuet's own origin using the loaded page's content or provider.
    private func resourceRequested(_ request: ResourceRequest) {
        requests.answer(
            request,
            content: source?.content ?? .none,
            contentSecurityPolicy: owner?.contentSecurityPolicy,
            windowName: ownerName
        )
    }

    /// Cancels pending requests and detaches from the `WLWebView` before its owner window is destroyed.
    func tearDown() {
        requests.cancelAll()
        layerView = nil
    }

    // MARK: Navigation

    /// Processes `NavigationStarting`; disallowed navigations were already cancelled synchronously on the windows
    /// thread, and the rest of their ``NavigationPolicy/Decision`` is applied here.
    private func navigationStarting(_ id: UInt64, to text: String, from current: String?, isAllowed: Bool) {
        guard let source, let url = URL(string: text) else {
            return
        }
        guard isAllowed else {
            NavigationPolicy.decide(url, target: .mainFrame, rules: source.rules)
                .apply(to: url, in: owner, openExternally: openExternally)
            return
        }
        // Fragment navigations share the same base URL.
        let mayStayInPage = url.fragment != nil && text.prefix { $0 != "#" } == current?.prefix { $0 != "#" }
        navigation = Navigation(id: id, mayStayInPage: mayStayInPage)
        if !mayStayInPage {
            // Queue outgoing bridge updates until the new page sends `hello`.
            owner?.bridge?.navigationStarted()
        }
    }

    /// Handles `ContentLoading` when a new document replaces the previous page.
    private func contentLoading(_ id: UInt64, isErrorPage: Bool) {
        guard let navigation, navigation.id == id else {
            return
        }
        if navigation.mayStayInPage {
            owner?.bridge?.navigationStarted()
        }
        self.navigation?.hasDocument = true
        self.navigation?.isErrorPage = isErrorPage
    }

    /// Notifies the window when the page finishes loading, or restores the bridge if navigation failed without
    /// replacing the document.
    private func navigationCompleted(_ id: UInt64, isExpected: Bool, code: Int) {
        // Ignore stale or cancelled navigations that never became the active one.
        guard let navigation, navigation.id == id else {
            return
        }
        self.navigation = nil
        if navigation.hasDocument, !navigation.isErrorPage {
            owner?.pageDidLoad()
            return
        }
        if !navigation.hasDocument, !navigation.mayStayInPage {
            owner?.bridge?.navigationFailed()
        }
        if !isExpected {
            SDLogger.swiftDuet.warning("\(ownerName): the page could not be loaded: WebView2's error \(code)")
        }
    }

    /// Handles `target="_blank"` and `window.open` requests via ``NavigationPolicy`` (new webviews are never created).
    private func newWindowRequested(_ url: String) {
        guard let source, let url = URL(string: url) else {
            return
        }
        NavigationPolicy.decide(url, target: .newWindow, rules: source.rules)
            .apply(to: url, in: owner, openExternally: openExternally)
    }

    /// Logs that one of the browser's processes ended. If it's the page's, the window loads its page again; if it's the
    /// browser's, the webview is gone with it, and the window stays blank: its bridge is closed, so that the questions
    /// waiting end, and those asked afterwards fail at once.
    private func processFailed(_ code: Int, isPageLost: Bool) {
        if isPageLost {
            SDLogger.swiftDuet.error("\(ownerName): the webview's content process terminated")
            if code == Self.renderProcessExited {
                owner?.contentProcessDidEnd()
            }
            else {
                owner?.bridge = nil
            }
        }
        else {
            SDLogger.swiftDuet.warning("\(ownerName): one of the webview's processes failed: WebView2's kind \(code)")
        }
    }
}

/// C completion callback receiving a script's JSON result or `nil` on failure.
private func finishScript(_ context: UnsafeMutableRawPointer, _ json: UnsafePointer<UInt16>?) {
    Completion<String?>.finish(context, with: String(utf16: json))
}
