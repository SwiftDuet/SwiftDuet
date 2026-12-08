import Foundation

// MARK: - WebKitGTKWebView

/// The WebKitGTK webview of an attached ``Window``, on Linux.
///
/// The webview, a ``WebKitView``, is on GTK's thread: this object tells it which page to load, carries the bridge's
/// messages to it, answers the page's requests through ``PageRequests``, and turns its events, which arrive a moment
/// after they happen, into the window's, such as where its page is. The platform's window shows ``view``.
@MainActor
final class WebKitGTKWebView {
    /// The window whose page this webview shows.
    private weak var owner: Window?
    /// WebKit's webview, on GTK's thread.
    let view: WebKitView
    /// Passes on the webview's events.
    private let events = EventRelay<WebKitView.Event>()
    /// Answers the page's requests to SwiftDuet's origin.
    private let requests = PageRequests()
    /// The page to show, or `nil` if there's none.
    private var source: PageSource?
    /// The number of the page to show, which the webview's events carry.
    private var page = 0
    /// Opens a URL in the system's browser or mail client; set by the platform's window.
    var openExternally: (URL) -> Void = { _ in }

    /// The owner's class name, for log messages.
    private var ownerName: String {
        owner.map { String(describing: type(of: $0)) } ?? "Window"
    }

    /// Creates the webview of `owner`, drawing a background under the page or not, and sharing the web process of
    /// `peer` if it's given.
    init(owner: Window, drawsBackground: Bool, sharingProcessWith peer: WebKitGTKWebView?) {
        self.owner = owner
        let send = events.sink()
        let related = peer?.view
        view = GTKThread.sync {
            WebKitView(drawsBackground: drawsBackground, relatedTo: related, send: send)
        }
        events.handle = { [weak self] event in
            self?.receive(event)
        }
    }

    /// Stops what the webview does for its page, and destroys it, before its window is destroyed.
    func tearDown() {
        events.handle = nil
        requests.cancelAll()
        let view = view
        GTKThread.post {
            view.tearDown()
        }
    }

    // MARK: Page

    /// Loads a page, with the bridge for its origin: SwiftDuet's own, or that of an ``ExternalPage``. A
    /// ``WebSitePage`` has none.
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

    /// Measures the size of the content area that fits the page, with ``MeasureScript``. The result is `nil` if the
    /// page can't be measured.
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

    /// Has WebKit do an editing command in the page, such as `Copy`, as its menu item would.
    func performEdit(_ command: String) {
        let view = view
        GTKThread.post {
            view.performEdit(command)
        }
    }

    /// Sends a message to the page's `be.js`.
    private func deliver(_ message: String) {
        let view = view
        GTKThread.post {
            view.deliver(message)
        }
    }

    // MARK: Events

    /// Handles an event of the webview. Those of a page that another took the place of are ignored.
    private func receive(_ event: WebKitView.Event) {
        switch event {
        case let .started(page):
            guard page == self.page else {
                return
            }
            // Changes wait for the new document's `hello`.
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
