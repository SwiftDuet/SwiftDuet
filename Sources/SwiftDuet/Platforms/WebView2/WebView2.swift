import Foundation
import Synchronization
import WindowsLayer

// MARK: - WebView2

/// The WebView2 webview of an attached ``Window``, on Windows.
///
/// It serves the page, injects `be.js`, carries the bridge's messages, applies the navigation policy, and tells the
/// window when its page loads and where it is. It fills the content area of the platform's window.
@MainActor
final class WebView2: LayerWebViewOwner {
    /// A navigation of the main frame.
    private struct Navigation {
        /// WebView2's identifier.
        let id: UInt64
        /// Whether it may only move within the page, as a link to one of its sections does. A reload of a page at one
        /// of its sections looks the same until a new document replaces it.
        let mayStayInPage: Bool
        /// Whether a new document replaced the page.
        var hasDocument = false
        /// Whether that document is WebView2's own page about an error.
        var isErrorPage = false
    }

    /// The navigation rules of the page to show, which the windows' thread asks about: WebView2 waits for whether a
    /// navigation is allowed, and that thread can't wait for the main actor. So a navigation that reaches the page's
    /// callback is cancelled there, and the window learns of it afterwards.
    private final class Gate: Sendable {
        /// The rules, or `nil` if there's no page.
        private let rules = Mutex<NavigationPolicy.Rules?>(nil)

        /// Sets the rules.
        func set(_ rules: NavigationPolicy.Rules?) {
            self.rules.withLock { $0 = rules }
        }

        /// Whether the main frame may go to a URL.
        func allows(_ url: String) -> Bool {
            guard let rules = rules.withLock({ $0 }), let url = URL(string: url) else {
                return false
            }
            return NavigationPolicy.decide(url, target: .mainFrame, rules: rules) == .allow
        }
    }

    /// The directory of the pages' data, such as local storage and cookies: one named after the application's
    /// executable, in the user's local data. Tests replace it before the first webview.
    static var dataFolder: URL = {
        let manager = FileManager.default
        let data = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.temporaryDirectory
        let executable = Bundle.main.executableURL?.deletingPathExtension().lastPathComponent ?? "SwiftDuet"
        return data.appending(path: executable).appending(path: "WebView2")
    }()

    /// Whether the user was told that there can be no webviews.
    private static var hasFailed = false

    /// WebView2's `COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED`: the page's process ended, and the browser's
    /// goes on, so the page can load again.
    private static let renderProcessExited = 1

    /// The window whose page this webview shows.
    private weak var owner: Window?
    /// The layer's webview, or `nil` if it couldn't be created or is torn down.
    private(set) var layerView: OpaquePointer?
    /// The number of the page loaded last, to ignore what arrives late for a page that another replaced.
    private(set) var page: UInt64 = 0
    /// What the windows' thread asks about navigations.
    private let gate = Gate()
    /// The page to show.
    private var source: PageSource?
    /// The navigation in course.
    private var navigation: Navigation?
    /// Answers the page's requests to SwiftDuet's origin.
    private let requests = PageRequests()

    /// Opens a URL in the system's browser or mail client; set by the platform's window.
    var openExternally: (URL) -> Void = { _ in }

    /// The owner's class name, for log messages.
    private var ownerName: String {
        owner.map { String(describing: type(of: $0)) } ?? "Window"
    }

    /// Starts creating the webview of `owner`, which fills the content area of `window`, a layer's window, drawing a
    /// background under the page or not.
    init(owner: Window, window: OpaquePointer, drawsBackground: Bool) {
        self.owner = owner
        let gate = gate
        layerView = createLayerView(in: window, drawsBackground: drawsBackground) { gate.allows($0) }
    }

    /// Handles an event.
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
        case let .messageReceived(message, sender):
            messageReceived(message, from: sender)
        case let .resourceRequested(request):
            resourceRequested(request)
        case let .processFailed(code, isPageLost):
            processFailed(code, isPageLost: isPageLost)
        case let .sourceChanged(url):
            owner?.locationDidChange(to: url.flatMap { URL(string: $0) })
        }
    }

    /// The webview can't be created, so the page won't be shown: writes why to the log and, if the application is
    /// running, tells the user and terminates it, because it's the same for every window.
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

    /// How `be.js` sends messages to WebView2 and receives those of ``deliver(_:)``. WebView2 injects scripts in every
    /// frame, but only the main one may have `be`.
    private static let channel = #"""
    if (window.top !== window) return;
    const channel = window.chrome.webview;
    const postMessage = channel.postMessage.bind(channel);
    const connect = receive => {
      channel.addEventListener("message", event => receive(event.data));
    };
    """#

    /// Loads a page, with the bridge for its origin: SwiftDuet's own, or that of an ``ExternalPage``. A
    /// ``WebSitePage`` has none.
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
        load(source.url, script: BeScript.source(channel: Self.channel))
    }

    /// Loads a URL in the webview, with a script that runs in every frame before any of the page's own, as a new page.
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

    /// Has the page do an edit command as if the user pressed its key, such as Ctrl+C to copy: the page receives the
    /// key, and the webview does the command, unless the page prevents it.
    func performEdit(_ command: WLEditCommand) {
        if let layerView {
            WLWebViewPerformEdit(layerView, command)
        }
    }

    /// Runs a script in the page, and passes its result, in JSON, to `completion`, or `nil` if there's none. The
    /// completion is always called, once.
    func execute(_ script: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        let answer = Completion(completion)
        guard let layerView else {
            answer.finish(with: nil)
            return
        }
        script.withUTF16Text { WLWebViewExecuteScript(layerView, $0, finishScript, answer.context) }
    }

    /// Measures the size of the content area that fits the page, with ``MeasureScript``. The result is `nil` if the
    /// page can't be measured.
    func measurePage(minimum: Size, maximum: Size, completion: @escaping @MainActor (Size?) -> Void) {
        let script = "((minimumWidth, maximumWidth) => {\n" + MeasureScript.body
            + "\n})(\(minimum.width), \(maximum.width))"
        execute(script) { json in
            guard let json, let numbers = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)) else {
                completion(nil)
                return
            }
            completion(MeasureScript.size(from: numbers, minimum: minimum, maximum: maximum))
        }
    }

    /// Passes a message from the page to the bridge, if it comes from the page's origin.
    private func messageReceived(_ message: LayerWebViewEvent.Message, from sender: String?) {
        let sender = sender.flatMap { URL(string: $0) }.flatMap { Origin($0) }
        guard let sender, sender == source?.origin, let bridge = owner?.bridge else {
            let name = sender.map { String(describing: $0) } ?? "an unknown origin"
            SDLogger.swiftDuet.warning("\(ownerName): ignored a message to the backend from the main frame of \(name)")
            return
        }
        switch message {
        case let .text(text): bridge.receive(text)
        case let .json(json): bridge.receiveInvalidBody(json)
        }
    }

    /// Answers a request to SwiftDuet's own origin with an error at once, or with the response of the page's provider
    /// when it comes.
    private func resourceRequested(_ request: ResourceRequest) {
        requests.answer(
            request,
            content: source?.content ?? .none,
            contentSecurityPolicy: owner?.contentSecurityPolicy,
            windowName: ownerName
        )
    }

    /// Stops what the webview still does for its page, before the window is destroyed with it. Afterwards, the webview
    /// does nothing.
    func tearDown() {
        requests.cancelAll()
        layerView = nil
    }

    // MARK: Navigation

    /// A navigation starts, if ``NavigationPolicy`` allows it. What it says of any other is done: the windows' thread
    /// already cancelled it.
    private func navigationStarting(_ id: UInt64, to text: String, from current: String?, isAllowed: Bool) {
        guard let source, let url = URL(string: text) else {
            return
        }
        guard isAllowed else {
            apply(NavigationPolicy.decide(url, target: .mainFrame, rules: source.rules), to: url)
            return
        }
        // A section of the current page has a fragment, and is otherwise the page's URL.
        let mayStayInPage = url.fragment != nil && text.prefix { $0 != "#" } == current?.prefix { $0 != "#" }
        navigation = Navigation(id: id, mayStayInPage: mayStayInPage)
        if !mayStayInPage {
            // Changes wait for the new page's `hello`.
            owner?.bridge?.navigationStarted()
        }
    }

    /// A new document takes the page's place.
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

    /// Tells the window that its page has finished loading, or restores the bridge to the page that stays.
    private func navigationCompleted(_ id: UInt64, isExpected: Bool, code: Int) {
        // Not the one that was cancelled, nor the one that another interrupted.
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

    /// `target="_blank"` and `window.open` never create a webview: windows are created in Swift.
    private func newWindowRequested(_ url: String) {
        guard let source, let url = URL(string: url) else {
            return
        }
        apply(NavigationPolicy.decide(url, target: .newWindow, rules: source.rules), to: url)
    }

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

/// Receives the result of a script, in JSON, or `nil` if there's none.
private func finishScript(_ context: UnsafeMutableRawPointer, _ json: UnsafePointer<UInt16>?) {
    Completion<String?>.finish(context, with: String(utf16: json))
}
