import Foundation

// MARK: - WebKitGTKWebView

/// Main-actor coordinator for a ``Window``'s ``WebKitView`` on Linux.
///
/// The underlying ``WebKitView`` lives on GTK's thread; this class sends page operations to it, serves custom-scheme
/// requests via ``PageRequests``, forwards bridge messages, and translates relayed events into ``Window`` callbacks.
/// ``NativeWindow`` embeds ``view``.
@MainActor
final class WebKitGTKWebView {
    /// Owning window.
    private weak var owner: Window?
    /// Underlying WebKitGTK webview living on GTK's thread.
    let view: WebKitView
    /// Relays events from GTK's thread to the main actor.
    private let events = EventRelay<WebKitView.Event>()
    /// Handles requests to SwiftDuet's origin.
    private let requests = PageRequests()
    /// Resolved page source for the current page, or `nil`.
    private var source: PageSource?
    /// Sequence number of the current page load, used to filter stale events.
    private var page = 0
    /// Callback to open a URL in the system browser or mail client; set by ``NativeWindow``.
    var openExternally: (URL) -> Void = { _ in }

    /// Owning window class name for log messages.
    private var ownerName: String {
        owner.map { String(describing: type(of: $0)) } ?? "Window"
    }

    /// Creates the webview for `owner`, optionally painting a background (in `backgroundColor` if it's given) and
    /// sharing the web process of `peer`.
    init(owner: Window, drawsBackground: Bool, backgroundColor: Color?, sharingProcessWith peer: WebKitGTKWebView?) {
        self.owner = owner
        let send = events.sink()
        let related = peer?.view
        view = GTKThread.sync {
            WebKitView(
                drawsBackground: drawsBackground,
                backgroundColor: backgroundColor,
                relatedTo: related,
                send: send
            )
        }
        events.handle = { [weak self] event in
            self?.receive(event)
        }
    }

    /// Cancels pending requests and tears down the webview before its window is destroyed.
    func tearDown() {
        events.handle = nil
        requests.cancelAll()
        let view = view
        GTKThread.post {
            view.tearDown()
        }
    }

    // MARK: Page

    /// Loads `page`, configuring the bridge for local/external origins (``WebSitePage`` has no bridge).
    func load(_ page: any Page) {
        guard let owner else {
            return
        }
        owner.bridge = nil
        requests.cancelAll()
        self.page += 1
        source = PageSource(page, windowName: ownerName)
        guard let source else {
            return
        }
        if source.hasBridge {
            owner.bridge = Bridge(window: owner) { [weak self] message in
                self?.deliver(message)
            }
        }
        let view = view
        let number = self.page
        GTKThread.post {
            view.load(source.url, rules: source.rules, page: number, hasBridge: source.hasBridge)
        }
    }

    /// Measures the content size that fits the page using ``MeasureScript``, passing `nil` if measurement fails.
    func measurePage(minimum: Size, maximum: Size, completion: @escaping @MainActor (Size?) -> Void) {
        let view = view
        let arguments: [String: WebKitView.Argument] = [
            "minimumWidth": .number(minimum.width),
            "maximumWidth": .number(maximum.width),
        ]
        GTKThread.post {
            view.call(MeasureScript.body, arguments: arguments) { json in
                Task { @MainActor in
                    guard let json, let numbers = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)) else {
                        completion(nil)
                        return
                    }
                    completion(MeasureScript.size(from: numbers, minimum: minimum, maximum: maximum))
                }
            }
        }
    }

    /// Executes a WebKit editing command (such as `Copy`) in the page.
    func performEdit(_ command: String) {
        let view = view
        GTKThread.post {
            view.performEdit(command)
        }
    }

    /// Delivers a JSON bridge message to `be.js` in the page.
    private func deliver(_ message: String) {
        let view = view
        GTKThread.post {
            view.deliver(message)
        }
    }

    // MARK: Events

    /// Handles a webview event, discarding stale events from superseded pages.
    private func receive(_ event: WebKitView.Event) {
        switch event {
        case let .started(page):
            guard page == self.page else {
                return
            }
            // Queue outgoing bridge updates until the new document sends `hello`.
            owner?.bridge?.navigationStarted()
        case let .failed(page, isProvisional):
            if page == self.page, isProvisional {
                owner?.bridge?.navigationFailed()
            }
        case let .finished(page):
            if page == self.page {
                owner?.pageDidLoad()
            }
        case let .message(page, message):
            guard page == self.page, let bridge = owner?.bridge else {
                return
            }
            switch message {
            case let .text(text): bridge.receive(text)
            case let .other(json): bridge.receiveInvalidBody(json)
            }
        case let .request(page, request):
            requests.answer(
                request,
                content: page == self.page ? source?.content ?? .none : .none,
                contentSecurityPolicy: owner?.contentSecurityPolicy,
                windowName: ownerName
            )
        case let .openExternally(url):
            openExternally(url)
        case let .ignored(reason):
            SDLogger.swiftDuet.warning("\(ownerName): \(reason)")
        case let .terminated(page):
            guard page == self.page else {
                return
            }
            SDLogger.swiftDuet.error("\(ownerName): the webview's content process terminated")
            owner?.contentProcessDidEnd()
        case let .location(page, url):
            if page == self.page {
                owner?.locationDidChange(to: url)
            }
        case let .callback(page, url):
            if page == self.page {
                owner?.callbackReached(url)
            }
        }
    }
}
