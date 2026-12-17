import Foundation
import WindowsLayer

// MARK: - LayerWebViewOwner

/// What owns a webview of the layer's, which fills the content area of a layer's window and ends with it, and receives
/// its events: ``WebView2`` and ``PrintWebView2``.
///
/// The browser creates the webview later. Meanwhile, the page to load waits. The events arrive a moment after they
/// happen, in order. None arrives once the owner's ``layerView`` is `nil`, nor of a page after another takes its place,
/// except for its requests.
@MainActor
protocol LayerWebViewOwner: AnyObject {
    /// The layer's webview, or `nil` once it's gone.
    var layerView: OpaquePointer? { get }
    /// The number of the page loaded last, as given to `WLWebViewLoad`.
    var page: UInt64 { get }
    /// Handles an event.
    func receive(_ event: LayerWebViewEvent)
}

extension LayerWebViewOwner {
    /// Creates the webview of a layer's window, which has one at most, whose events go to this owner.
    ///
    /// - Parameters:
    ///   - window: The layer's window.
    ///   - drawsBackground: Whether it draws a background under the page.
    ///   - allowsNavigation: The function that answers whether the page may go to a URL. The browser calls it on the
    /// windows' thread, and waits for it, so it mustn't wait for the main actor.
    /// - Returns: The layer's webview, or `nil` if it can't be created.
    func createLayerView(
        in window: OpaquePointer,
        drawsBackground: Bool,
        allowsNavigation: @escaping @Sendable (String) -> Bool
    ) -> OpaquePointer? {
        let context = WebViewContext(allowsNavigation: allowsNavigation)
        context.owner = self
        let reference = Unmanaged.passRetained(context)
        let memory = LayerMemory()
        var options = WLWebViewOptions(
            dataFolder: memory.text(WebView2.dataFolder.windowsPath),
            servedURLs: memory.text("\(Origin.app)/*"),
            drawsBackground: drawsBackground
        )
        var handlers = WLWebViewHandlers(
            receive: receiveWebViewEvent,
            allowsNavigation: allowsWebViewNavigation,
            release: releaseWebView
        )
        let view = withExtendedLifetime(memory) {
            WLWebViewCreate(window, &options, &handlers, reference.toOpaque())
        }
        if view == nil {
            reference.release()
        }
        return view
    }
}

// MARK: - LayerWebViewEvent

/// What happened in a webview of the layer's, with what the layer passed copied, so that it can go to the main actor.
enum LayerWebViewEvent: Sendable {
    /// What a message of a page has.
    enum Message: Sendable, Equatable {
        /// Text.
        case text(String)
        /// Another value, in JSON.
        case json(String)
    }

    /// It can't be created.
    case failed(WindowsError)
    /// The page is about to go from `current` to `url`, unless it isn't allowed.
    case navigationStarting(navigation: UInt64, url: String, current: String?, isAllowed: Bool)
    /// A new document took the page's place. It may be the browser's own page about an error.
    case contentLoading(navigation: UInt64, isErrorPage: Bool)
    /// A navigation ended. Without success, it may have been cancelled; `code` is the browser's for why it failed.
    case navigationCompleted(navigation: UInt64, isSuccess: Bool, isCancelled: Bool, code: Int)
    /// The page asked to open a URL in a new window, which it never does.
    case newWindowRequested(url: String)
    /// The main frame sent a message. Its sender is a URL.
    case messageReceived(Message, sender: String?)
    /// The page asked for one of the URLs served, and waits for the answer.
    case resourceRequested(ResourceRequest)
    /// One of the browser's processes ended, which may be the page's; `code` is the browser's for which.
    case processFailed(code: Int, isPageLost: Bool)
    /// The page's address changed, to `url`, or to none.
    case sourceChanged(url: String?)

    /// Creates an event from the layer's, or `nil` if it has nothing to say.
    fileprivate init?(_ event: WLWebViewEvent) {
        let url = String(utf16: event.url)
        switch event.kind {
        case .failed:
            self = .failed(WindowsError(result: event.result))
        case .navigationStarting:
            self = .navigationStarting(
                navigation: event.navigation,
                url: url ?? "",
                current: String(utf16: event.currentURL),
                isAllowed: event.isAllowed
            )
        case .contentLoading:
            self = .contentLoading(navigation: event.navigation, isErrorPage: event.isErrorPage)
        case .navigationCompleted:
            self = .navigationCompleted(
                navigation: event.navigation,
                isSuccess: event.isSuccess,
                isCancelled: event.isCancelled,
                code: Int(event.code)
            )
        case .newWindowRequested:
            self = .newWindowRequested(url: url ?? "")
        case .messageReceived:
            let message = String(utf16: event.text).map { Message.text($0) }
            self = .messageReceived(message ?? .json(String(utf16: event.json) ?? "nothing"), sender: url)
        case .resourceRequested:
            guard let request = event.request else {
                return nil
            }
            self = .resourceRequested(ResourceRequest(
                request,
                url: url,
                method: String(utf16: event.method),
                range: String(utf16: event.range)
            ))
        case .processFailed:
            self = .processFailed(code: Int(event.code), isPageLost: event.isPageLost)
        case .sourceChanged:
            self = .sourceChanged(url: url)
        }
    }
}

// MARK: - ResourceRequest

/// A request of a page for one of the URLs served. One that isn't answered is left to the browser.
final class ResourceRequest: Sendable {
    /// The URL.
    let url: String?
    /// The method, such as `GET`.
    let method: String?
    /// The `Range` header, such as `bytes=0-1023`, if the request has one.
    let range: String?
    /// The layer's request, or `nil` once it's answered. Only the main actor uses it, until no one does.
    private nonisolated(unsafe) var layerRequest: OpaquePointer?

    /// Creates a request from the layer's.
    fileprivate init(_ request: OpaquePointer, url: String?, method: String?, range: String?) {
        self.url = url
        self.method = method
        self.range = range
        layerRequest = request
    }

    deinit {
        if let layerRequest {
            WLResourceRequestAbandon(layerRequest)
        }
    }

    /// Answers the request. Only the first answer counts.
    ///
    /// - Parameters:
    ///   - status: The status, such as 200.
    ///   - reason: What HTTP calls the status.
    ///   - headers: The headers.
    ///   - body: The content.
    @MainActor
    func respond(status: Int, reason: String, headers: [String: String], body: Data) {
        guard let request = layerRequest else {
            return
        }
        layerRequest = nil
        let lines = headers.map { "\($0): \($1)" }.joined(separator: "\r\n")
        let memory = LayerMemory()
        withExtendedLifetime(memory) {
            body.withUnsafeBytes { bytes in
                WLResourceRequestRespond(
                    request,
                    Int32(clamping: status),
                    memory.text(reason),
                    memory.text(lines),
                    bytes.bindMemory(to: UInt8.self).baseAddress,
                    bytes.count
                )
            }
        }
    }
}

// MARK: - The layer's handlers

/// What the events of a layer's webview pass through, which lives as long as that webview.
private final class WebViewContext: Sendable {
    /// What owns the webview.
    @MainActor weak var owner: any LayerWebViewOwner?
    /// Answers whether the page may go to a URL.
    let allowsNavigation: @Sendable (String) -> Bool

    /// Creates the context of a webview that asks `allowsNavigation`.
    init(allowsNavigation: @escaping @Sendable (String) -> Bool) {
        self.allowsNavigation = allowsNavigation
    }
}

/// Receives the events of the layer's webviews, on the windows' thread, and passes on, to their owners, those that
/// still matter: those of the page loaded last, and failures. A request of a page loaded before is abandoned, rather
/// than answered with the content of the page that took its place.
private func receiveWebViewEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLWebViewEvent>) {
    guard let converted = LayerWebViewEvent(event.pointee) else {
        return
    }
    let page = event.pointee.page
    let context = Unmanaged<WebViewContext>.fromOpaque(context).takeUnretainedValue()
    onMainActor {
        guard let owner = context.owner, owner.layerView != nil else {
            return
        }
        switch converted {
        case .failed, .processFailed:
            owner.receive(converted)
        default:
            if page == owner.page {
                owner.receive(converted)
            }
        }
    }
}

/// Answers whether the page of a webview of the layer's may go to a URL, on the windows' thread.
private func allowsWebViewNavigation(_ context: UnsafeMutableRawPointer, _ url: UnsafePointer<UInt16>) -> Bool {
    Unmanaged<WebViewContext>.fromOpaque(context).takeUnretainedValue().allowsNavigation(String(utf16: url))
}

/// Releases what a webview of the layer's holds, which no longer exists.
private func releaseWebView(_ context: UnsafeMutableRawPointer) {
    Unmanaged<WebViewContext>.fromOpaque(context).release()
}
