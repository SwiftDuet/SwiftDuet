import Foundation
import WindowsLayer

// MARK: - PrintWebView2

/// A hidden WebView2 instance and off-screen window used to load and print a document on Windows.
///
/// Because each `WLWindow` hosts at most one webview, printing uses a dedicated hidden window. The document is served
/// using the same origin rules as the owning window, but without `be.js` or the bridge, and navigation to other pages
/// is blocked. PDF documents are rendered by WebView2's built-in PDF viewer.
@MainActor
final class PrintWebView2: LayerWebViewOwner {
    /// Hidden `WLWindow`, or `nil` once destroyed.
    private var layerWindow: OpaquePointer?
    /// `WLWebView` pointer, or `nil` if creation failed or torn down.
    private(set) var layerView: OpaquePointer?
    /// Page sequence number (the document load uses `1`).
    private(set) var page: UInt64 = 0
    /// Resolved page source for the document being printed.
    private let source: PageSource
    /// Owning window requesting the print job.
    private weak var owner: Window?
    /// Owning window class name for log messages.
    private let ownerName: String
    /// Handles intercepted requests to SwiftDuet's origin while loading the document.
    private let requests = PageRequests()
    /// WebView2 identifier of the active document navigation, once started.
    private var navigation: UInt64?
    /// Tracks whether the document has begun loading and whether WebView2 substituted an error page.
    private var hasDocument = false
    private var isErrorPage = false
    /// Completion callback for `load(completion:)`, cleared once invoked.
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

    /// Prints the loaded document silently with `settings` and calls `completion` once with the status and underlying
    /// `WindowsError`.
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

    /// Exports the loaded document to a PDF file at `path` (ignoring printer name, copies, and duplex settings) and
    /// calls
    /// `completion` once with the status and underlying `WindowsError`.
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

    /// Cancels pending requests and destroys the webview and its hidden window.
    func tearDown() {
        completion = nil
        requests.cancelAll()
        layerView = nil
        destroyLayerWindow()
    }

    /// Destroys the hidden `WLWindow` (and its webview) if still alive.
    private func destroyLayerWindow() {
        if let layerWindow {
            self.layerWindow = nil
            WLWindowDestroy(layerWindow)
        }
    }

    /// Handles a webview event.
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

    /// Invokes `completion` once with `loaded` and clears it.
    private func end(loaded: Bool) {
        let completion = completion
        self.completion = nil
        completion?(loaded)
    }
}

/// Print outcome status and underlying Windows error code.
private typealias Printing = (status: WLPrintStatus, error: WindowsError)

/// C callback completing a `WLWebViewPrint` or `WLWebViewPrintToPDF` operation.
private func finishPrinting(_ context: UnsafeMutableRawPointer, _ result: WLResult, _ status: WLPrintStatus) {
    Completion<Printing>.finish(context, with: (status, WindowsError(result: result)))
}
