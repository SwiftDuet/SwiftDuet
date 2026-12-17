import Foundation
import WindowsLayer

// MARK: - PrintWebView2

/// A WebView2 webview in a window that is never shown, which loads a document to print it, on Windows.
///
/// A window has one webview at most, so the webview has a window of its own. The document is served as its window's
/// page would be, but has neither `be.js` nor the bridge, and can't go to another page. A PDF document is shown by
/// WebView2's own viewer.
@MainActor
final class PrintWebView2: LayerWebViewOwner {
    /// The layer's window, which is never shown, or `nil` once it's destroyed.
    private var layerWindow: OpaquePointer?
    /// The layer's webview, or `nil` if it couldn't be created or is torn down.
    private(set) var layerView: OpaquePointer?
    /// The number of the page loaded last: the document is the first.
    private(set) var page: UInt64 = 0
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

    /// Creates the hidden window and webview that print `source` for `owner`, or `nil` if the window or the webview
    /// can't be created.
    init?(source: PageSource, owner: Window) {
        self.source = source
        self.owner = owner
        ownerName = String(describing: type(of: owner))
        let window: OpaquePointer
        do {
            window = try NativeWindow.createLayerWindow {
                $0.isToolWindow = true
                $0.canClose = false
            }
        }
        catch {
            SDLogger.swiftDuet.warning("\(ownerName): the window that prints could not be created: \(error)")
            return nil
        }
        layerWindow = window
        let origin = source.origin
        layerView = createLayerView(in: window, drawsBackground: true) { url in
            URL(string: url).flatMap { Origin($0) } == origin
        }
        guard layerView != nil else {
            SDLogger.swiftDuet.warning("\(ownerName): the webview that prints could not be created")
            destroyLayerWindow()
            return nil
        }
    }

    isolated deinit {
        destroyLayerWindow()
    }

    /// Loads the document, and calls `completion`, once, with whether it loaded: `false` at once if the webview was
    /// torn down.
    func load(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
        guard let layerView else {
            end(loaded: false)
            return
        }
        page += 1
        source.url.absoluteString.withUTF16Text { WLWebViewLoad(layerView, $0, nil, page) }
    }

    /// Prints the document, without a dialog, and passes to `completion` how printing ended, with the browser's result,
    /// which says why when it failed. The completion is always called, once.
    func print(
        _ settings: PrintSettings,
        completion: @escaping @MainActor @Sendable (WLPrintStatus, WindowsError) -> Void
    ) {
        let answer = Completion<Printing> { completion($0.status, $0.error) }
        guard let layerView else {
            answer.finish(with: (.failed, .aborted))
            return
        }
        settings.withLayerSettings { WLWebViewPrint(layerView, $0, finishPrinting, answer.context) }
    }

    /// Prints the document to a PDF file, without a dialog, and passes to `completion` how printing ended, with the
    /// browser's result, which says why when it failed. The printer's name, the copies and the duplex don't matter. The
    /// completion is always called, once.
    func printToPDF(
        at path: String,
        settings: PrintSettings,
        completion: @escaping @MainActor @Sendable (WLPrintStatus, WindowsError) -> Void
    ) {
        let answer = Completion<Printing> { completion($0.status, $0.error) }
        guard let layerView else {
            answer.finish(with: (.failed, .aborted))
            return
        }
        path.withUTF16Text { path in
            settings.withLayerSettings { WLWebViewPrintToPDF(layerView, path, $0, finishPrinting, answer.context) }
        }
    }

    /// Stops what the webview does, and destroys it with its window.
    func tearDown() {
        completion = nil
        requests.cancelAll()
        layerView = nil
        destroyLayerWindow()
    }

    /// Destroys the layer's window and its webview, if they still exist.
    private func destroyLayerWindow() {
        if let layerWindow {
            self.layerWindow = nil
            WLWindowDestroy(layerWindow)
        }
    }

    /// Handles an event.
    func receive(_ event: LayerWebViewEvent) {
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
                // The document itself isn't allowed: no navigation of its will complete.
                if navigation == nil {
                    end(loaded: false)
                }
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

/// How printing ended, and the browser's result.
private typealias Printing = (status: WLPrintStatus, error: WindowsError)

/// Receives how printing a page ended.
private func finishPrinting(_ context: UnsafeMutableRawPointer, _ result: WLResult, _ status: WLPrintStatus) {
    Completion<Printing>.finish(context, with: (status, WindowsError(result: result)))
}
