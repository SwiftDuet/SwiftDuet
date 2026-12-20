import Foundation
import WindowsLayer

// MARK: - LayerWebViewOwner

/// An owner of a WindowsLayer webview (`WLWebView`), such as ``WebView2`` or ``PrintWebView2``, that hosts it inside a
/// native window and receives its events.
///
/// The underlying WebView2 controller is created asynchronously; initial page loads are queued by the C layer until it
/// is ready. Events arrive asynchronously in order on the main actor. Once ``layerView`` becomes `nil`, no further
/// events are delivered, and stale events from superseded pages are ignored (except pending resource requests).
@MainActor
protocol LayerWebViewOwner: AnyObject {
    /// Underlying `WLWebView` pointer, or `nil` once torn down.
    var layerView: OpaquePointer? { get }
    /// Sequence number of the most recently loaded page, matching the value passed to `WLWebViewLoad`.
    var page: UInt64 { get }
    /// Handles a webview event delivered on the main actor.
    func receive(_ event: LayerWebViewEvent)
}

extension LayerWebViewOwner {
    /// Creates a `WLWebView` inside `window` (at most one per window), routing its events to this owner.
    ///
    /// - Parameters:
    ///   - window: Native `WLWindow` pointer.
    ///   - drawsBackground: Whether WebView2 paints an opaque background behind transparent page content.
    ///   - backgroundColor: The colour of that background, or `nil` for WebView2's white.
    ///   - isInspectable: Whether the user can open WebView2's developer tools.
    ///   - allowsNavigation: Synchronous predicate invoked on the windows thread; WebView2 blocks on it, so it must not
    /// hop to or wait on the main actor.
    /// - Returns: The `WLWebView` pointer, or `nil` if creation failed.
    func createLayerView(
        in window: OpaquePointer,
        drawsBackground: Bool,
        backgroundColor: Color? = nil,
        isInspectable: Bool = false,
        allowsNavigation: @escaping @Sendable (String) -> Bool
    ) -> OpaquePointer? {
        let context = WebViewContext(allowsNavigation: allowsNavigation)
        context.owner = self
        let reference = Unmanaged.passRetained(context)
        let memory = LayerMemory()
        var options = WLWebViewOptions(
            dataFolder: memory.text(WebView2.dataFolder.windowsPath),
            servedURLs: memory.text("\(Origin.app)/*"),
            drawsBackground: drawsBackground,
            hasBackgroundColor: backgroundColor != nil,
            backgroundColor: backgroundColor?.rgb ?? 0,
            isInspectable: isInspectable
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

/// Event emitted by a `WLWebView` with all C strings copied into Swift values for safe delivery to the main actor.
enum LayerWebViewEvent: Sendable {
    /// Payload of a message posted from JavaScript.
    enum Message: Sendable, Equatable {
        /// Plain text message.
        case text(String)
        /// Non-string value serialised as JSON.
        case json(String)
    }

    /// WebView2 creation failed.
    case failed(WindowsError)
    /// Navigation from `current` to `url` is starting (cancelled synchronously if `isAllowed` is `false`).
    case navigationStarting(navigation: UInt64, url: String, current: String?, isAllowed: Bool)
    /// A new document started loading in the main frame.
    case contentLoading(navigation: UInt64, isErrorPage: Bool)
    /// A navigation finished (`code` holds the WebView2 `COREWEBVIEW2_WEB_ERROR_STATUS`).
    case navigationCompleted(navigation: UInt64, isSuccess: Bool, isCancelled: Bool, code: Int)
    /// The page requested opening `url` in a new window (always suppressed).
    case newWindowRequested(url: String)
    /// The main frame posted a bridge message from `sender` URL, with the paths of the files that came with it, or
    /// `nil` if none came.
    case messageReceived(Message, sender: String?, files: [URL]?)
    /// The page requested an intercepted resource that is awaiting a response.
    case resourceRequested(ResourceRequest)
    /// A WebView2 browser or render process exited (`code` holds `COREWEBVIEW2_PROCESS_FAILED_KIND`).
    case processFailed(code: Int, isPageLost: Bool)
    /// The webview's current URL changed to `url` (or `nil`).
    case sourceChanged(url: String?)

    /// Converts a C `WLWebViewEvent`, returning `nil` if a required payload (such as a resource request) is missing.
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
            self = .messageReceived(
                message ?? .json(String(utf16: event.json) ?? "nothing"),
                sender: url,
                files: Self.files(event.files)
            )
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

    /// Decodes the null-separated paths, terminated by an extra null, of the files that came with a message, or returns
    /// `nil` if none came.
    private static func files(_ list: UnsafePointer<UInt16>?) -> [URL]? {
        guard let list else {
            return nil
        }
        var urls: [URL] = []
        var start = list
        while start.pointee != 0 {
            var end = start
            while end.pointee != 0 {
                end += 1
            }
            let path = String(decoding: UnsafeBufferPointer(start: start, count: end - start), as: UTF16.self)
            urls.append(URL(fileURLWithPath: path))
            start = end + 1
        }
        return urls
    }
}

// MARK: - ResourceRequest

/// An intercepted resource request awaiting a response. Abandoned automatically on deallocation if unanswered.
final class ResourceRequest: AnswerableRequest {
    /// Requested URL, or `nil` if unparseable.
    let url: URL?
    /// HTTP method (e.g. `GET`).
    let method: String?
    /// `Range` header value (e.g. `bytes=0-1023`), if present.
    let range: String?
    /// Underlying `WLResourceRequest` pointer, cleared once answered. Accessed on the main actor until deinit.
    private nonisolated(unsafe) var layerRequest: OpaquePointer?

    /// Wraps a `WLResourceRequest` pointer.
    fileprivate init(_ request: OpaquePointer, url: String?, method: String?, range: String?) {
        self.url = url.flatMap { URL(string: $0) }
        self.method = method
        self.range = range
        layerRequest = request
    }

    deinit {
        if let layerRequest {
            WLResourceRequestAbandon(layerRequest)
        }
    }

    /// Does nothing: a request is abandoned when it's deallocated, once the task that would have answered it ends.
    func abandon() {
    }

    /// Sends the HTTP response for this request. Subsequent calls are ignored.
    func answer(with response: SchemeResponse) {
        guard let request = layerRequest else {
            return
        }
        layerRequest = nil
        let lines = response.headers.map { "\($0): \($1)" }.joined(separator: "\r\n")
        let memory = LayerMemory()
        withExtendedLifetime(memory) {
            response.body.withUnsafeBytes { bytes in
                WLResourceRequestRespond(
                    request,
                    Int32(clamping: response.statusCode),
                    memory.text(response.reason),
                    memory.text(lines),
                    bytes.bindMemory(to: UInt8.self).baseAddress,
                    bytes.count
                )
            }
        }
    }
}

// MARK: - WindowsLayer callbacks

/// Retained bridge context shared between C callbacks and the main-actor webview owner for a `WLWebView`'s lifetime.
private final class WebViewContext: Sendable {
    /// Owning Swift webview wrapper.
    @MainActor weak var owner: any LayerWebViewOwner?
    /// Synchronous navigation predicate evaluated on the windows thread.
    let allowsNavigation: @Sendable (String) -> Bool

    /// Creates a callback context with the given navigation predicate.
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

/// C callback invoked synchronously on the windows thread to check whether navigation to `url` is allowed.
private func allowsWebViewNavigation(_ context: UnsafeMutableRawPointer, _ url: UnsafePointer<UInt16>) -> Bool {
    Unmanaged<WebViewContext>.fromOpaque(context).takeUnretainedValue().allowsNavigation(String(utf16: url))
}

/// C callback releasing the retained `WebViewContext` once the `WLWebView` is destroyed.
private func releaseWebView(_ context: UnsafeMutableRawPointer) {
    Unmanaged<WebViewContext>.fromOpaque(context).release()
}
