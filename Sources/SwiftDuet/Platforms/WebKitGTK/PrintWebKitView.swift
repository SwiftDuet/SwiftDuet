import Foundation

// MARK: - PrintWebKitView

/// A WebKitGTK webview that is never shown, which loads a document to print it, on Linux.
///
/// The webview, a ``WebKitView``, is on GTK's thread, without a window. The document is served as its window's page
/// would be, through ``PageRequests``, but has neither `be.js` nor the bridge, and can't go to another page.
@MainActor
final class PrintWebKitView {
    /// WebKit's webview, on GTK's thread.
    let view: WebKitView
    /// What the document is loaded from.
    private let source: PageSource
    /// The window that prints.
    private weak var owner: Window?
    /// The name of the window that prints, for log messages.
    private let ownerName: String
    /// Passes on the webview's events.
    private let events = EventRelay<WebKitView.Event>()
    /// Answers the document's requests to SwiftDuet's origin.
    private let requests = PageRequests()
    /// What to call when the document has loaded, or failed to; `nil` before it starts and after it ended.
    private var completion: (@MainActor (Bool) -> Void)?

    /// Creates the webview that prints `source` for `owner`, printing the page's backgrounds or not.
    init(source: PageSource, owner: Window, printsBackgrounds: Bool) {
        self.source = source
        self.owner = owner
        ownerName = String(describing: type(of: owner))
        let send = events.sink()
        view = GTKThread.sync {
            let view = WebKitView(drawsBackground: true, relatedTo: nil, send: send)
            view.setPrintsBackgrounds(printsBackgrounds)
            return view
        }
        events.handle = { [weak self] event in
            self?.receive(event)
        }
    }

    /// Loads the document, and calls `completion`, once, with whether it loaded.
    func load(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
        let view = view
        let source = source
        GTKThread.post {
            view.load(source.url, rules: source.rules, page: 1, hasBridge: false)
        }
    }

    /// Stops what the webview does, and destroys it.
    func tearDown() {
        completion = nil
        events.handle = nil
        requests.cancelAll()
        let view = view
        GTKThread.post {
            view.tearDown()
        }
    }

    /// Handles an event of the webview.
    private func receive(_ event: WebKitView.Event) {
        switch event {
        case .started, .message, .location, .callback:
            break
        case .failed:
            // Provisional or not, the document to print isn't whole, and a failed load never finishes.
            SDLogger.swiftDuet.warning("\(ownerName): the document to print could not be loaded")
            end(loaded: false)
        case .finished:
            end(loaded: true)
        case let .request(_, request):
            requests.answer(
                request,
                content: source.content,
                contentSecurityPolicy: owner?.contentSecurityPolicy,
                windowName: ownerName
            )
        case let .openExternally(url):
            SDLogger.swiftDuet.warning("\(ownerName): a document to print can't go to \(url)")
        case let .ignored(reason):
            SDLogger.swiftDuet.warning("\(ownerName): \(reason)")
        case .terminated:
            SDLogger.swiftDuet.warning("\(ownerName): the content process of the document to print terminated")
            end(loaded: false)
        }
    }

    /// Passes on whether the document loaded, the first time it's called.
    private func end(loaded: Bool) {
        let completion = completion
        self.completion = nil
        completion?(loaded)
    }
}
