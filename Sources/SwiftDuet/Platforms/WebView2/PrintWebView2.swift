import Foundation
import WindowsLayerBindings

// MARK: - PrintWebView2

/// A WebView2 webview in a window that is never shown, which loads a document to print it, on Windows.
///
/// A window has one webview at most, so the webview has a window of its own. The document is served as its window's
/// page would be, but has neither `be.js` nor the bridge, and can't go to another page. A PDF document is shown by
/// WebView2's own viewer.
@MainActor
final class PrintWebView2 {
    /// The window that is never shown.
    private let window: Win32Window
    /// WebView2's webview.
    private(set) var control: WebView2Control?
    /// What the document is loaded from.
    private let source: PageSource
    /// The window that prints.
    private weak var owner: Window?
    /// The name of the window that prints, for log messages.
    private let ownerName: String
    /// Answers the document's requests to SwiftDuet's origin.
    private let requests = PageRequests()
    /// The navigation to the document, once it started.
    private var navigation: UInt64?
    /// Whether a new document took the place of the blank one, and whether it's WebView2's own page about an error.
    private var hasDocument = false
    private var isErrorPage = false
    /// What to call when the document has loaded, or failed to; `nil` before it starts and after it ended.
    private var completion: (@MainActor (Bool) -> Void)?

    /// Creates the hidden window and webview that print `source` for `owner`, or `nil` if the window can't be created.
    init?(source: PageSource, owner: Window) {
        self.source = source
        self.owner = owner
        ownerName = String(describing: type(of: owner))
        var options = Win32Window.Options()
        options.isToolWindow = true
        options.canClose = false
        do {
            window = try Win32Window(options) { _ in }
        }
        catch {
            SDLogger.swiftDuet.warning("\(ownerName): the window that prints could not be created: \(error)")
            return nil
        }
        let origin = source.origin
        control = WebView2Control(
            in: window,
            options: WebView2Control.Options(
                dataFolder: WebView2.dataFolder.windowsPath,
                servedURLs: "\(Origin.app)/*",
                drawsBackground: true
            ),
            allowsNavigation: { url in
                URL(string: url).flatMap { Origin($0) } == origin
            },
            receive: { [weak self] event in
                self?.receive(event)
            }
        )
    }

    /// Loads the document, and calls `completion`, once, with whether it loaded.
    func load(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
        control?.load(source.url.absoluteString, script: nil)
    }

    /// Stops what the webview does, and destroys it with its window.
    func tearDown() {
        completion = nil
        requests.cancelAll()
        control = nil
        window.close()
    }

    /// Handles an event.
    private func receive(_ event: WebView2Control.Event) {
        switch event {
        case let .failed(error):
            SDLogger.swiftDuet.warning("\(ownerName): the webview that prints could not be created: \(error)")
            end(loaded: false)
        case let .navigationStarting(id, url, _, isAllowed):
            if isAllowed, navigation == nil {
                navigation = id
            }
            else if !isAllowed {
                SDLogger.swiftDuet.warning("\(ownerName): a document to print can't go to \(url)")
            }
        case let .contentLoading(id, isErrorPage):
            if id == navigation {
                hasDocument = true
                self.isErrorPage = isErrorPage
            }
        case let .navigationCompleted(id, isSuccess, _, code):
            guard id == navigation else {
                return
            }
            let loaded = isSuccess && hasDocument && !isErrorPage
            if !loaded {
                SDLogger.swiftDuet.warning(
                    "\(ownerName): the document to print could not be loaded: WebView2's error \(code)"
                )
            }
            end(loaded: loaded)
        case let .newWindowRequested(url):
            SDLogger.swiftDuet.warning("\(ownerName): a document to print can't open \(url)")
        case .messageReceived, .sourceChanged:
            break
        case let .resourceRequested(request):
            requests.answer(
                request,
                content: source.content,
                contentSecurityPolicy: owner?.contentSecurityPolicy,
                windowName: ownerName
            )
        case let .processFailed(_, isPageLost):
            if isPageLost {
                SDLogger.swiftDuet.warning("\(ownerName): the content process of the document to print terminated")
                end(loaded: false)
            }
        }
    }

    /// Passes on whether the document loaded, the first time it's called.
    private func end(loaded: Bool) {
        let completion = completion
        self.completion = nil
        completion?(loaded)
    }
}
