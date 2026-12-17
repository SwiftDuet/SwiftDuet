import Foundation

// MARK: - PrintWebKitView

/// A headless WebKitGTK webview used to load and print a document on Linux.
///
/// The underlying ``WebKitView`` lives on GTK's thread without a parent window. The document is served via
/// ``PageRequests`` under the same origin rules as the owning window, without `be.js` or the bridge, and navigation
/// away from the document is blocked.
@MainActor
final class PrintWebKitView {
    /// Underlying WebKitGTK webview on GTK's thread.
    let view: WebKitView
    /// Resolved page source for the document being printed.
    private let source: PageSource
    /// Owning window requesting the print job.
    private weak var owner: Window?
    /// Owning window class name for log messages.
    private let ownerName: String
    /// Relays events from GTK's thread to the main actor.
    private let events = EventRelay<WebKitView.Event>()
    /// Handles requests to SwiftDuet's origin while loading the document.
    private let requests = PageRequests()
    /// Completion callback for `load(completion:)`, cleared once invoked.
    private var completion: (@MainActor (Bool) -> Void)?

    /// Creates a headless ``WebKitView`` to print `source` for `owner`.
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

    /// Loads the document and calls `completion` once with whether loading succeeded.
    func load(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
        let view = view
        let source = source
        GTKThread.post {
            view.load(source.url, rules: source.rules, page: 1, hasBridge: false)
        }
    }

    /// Cancels pending requests and tears down the webview.
    func tearDown() {
        completion = nil
        events.handle = nil
        requests.cancelAll()
        let view = view
        GTKThread.post {
            view.tearDown()
        }
    }

    /// Handles a webview event delivered on the main actor.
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

    /// Invokes `completion` once with `loaded` and clears it.
    private func end(loaded: Bool) {
        let completion = completion
        self.completion = nil
        completion?(loaded)
    }
}
