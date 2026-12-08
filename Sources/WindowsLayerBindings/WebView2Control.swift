import Foundation
import WindowsLayer

// MARK: - WebView2Control

/// A WebView2 webview, which fills a window's content area and ends with the window.
///
/// The browser creates it later. Meanwhile, the page to load waits.
@MainActor
public final class WebView2Control {
    /// What a webview is like.
    public struct Options: Sendable {
        /// The path of the directory of the pages' data. That of the process's first webview is the one used.
        public var dataFolder: String
        /// The URLs whose requests are events, with `*` for any characters.
        public var servedURLs: String
        /// Whether it draws a background under the page.
        public var drawsBackground: Bool

        /// Creates the options of a webview.
        ///
        /// - Parameters:
        ///   - dataFolder: The path of the directory of the pages' data.
        ///   - servedURLs: The URLs whose requests are events, with `*` for any characters.
        ///   - drawsBackground: Whether it draws a background under the page.
        public init(dataFolder: String, servedURLs: String, drawsBackground: Bool) {
            self.dataFolder = dataFolder
            self.servedURLs = servedURLs
            self.drawsBackground = drawsBackground
        }
    }

    /// What a message of a page has.
    public enum Message: Sendable, Equatable {
        /// Text.
        case text(String)
        /// Another value, in JSON.
        case json(String)
    }

    /// What happened in a webview.
    public enum Event: Sendable {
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
    }

    /// What the events pass through, which lives as long as the layer's webview.
    private final class Context: Sendable {
        /// The webview the events are of.
        @MainActor weak var control: WebView2Control?
        /// Answers whether the page may go to a URL.
        let allowsNavigation: @Sendable (String) -> Bool

        /// Creates the context of a webview that asks `allowsNavigation`.
        init(allowsNavigation: @escaping @Sendable (String) -> Bool) {
            self.allowsNavigation = allowsNavigation
        }
    }

    /// The layer's webview, or `nil` if the window is closed.
    private var pointer: OpaquePointer? {
        window.pointer == nil ? nil : native
    }

    /// The layer's webview, which can't be used once the window is closed.
    private var native: OpaquePointer?

    /// The layer's webview, or `nil` if the window is closed, for the other files of the bindings.
    var layerView: OpaquePointer? {
        pointer
    }

    /// The window.
    private let window: Win32Window
    /// Receives the events.
    private let receive: @MainActor (Event) -> Void
    /// The number of pages loaded, to ignore what arrives late for a page that another replaced.
    private var page: UInt64 = 0

    /// Creates the webview of a window, which has one at most.
    ///
    /// The events arrive a moment after they happen, in order. None arrives after the window closes, nor of a page
    /// after another takes its place, except for its requests.
    ///
    /// - Parameters:
    ///   - window: The window.
    ///   - options: What the webview is like.
    ///   - allowsNavigation: The function that answers whether the page may go to a URL. The browser calls it on the
    /// windows' thread, and waits for it, so it mustn't wait for the main actor.
    ///   - receive: The function that receives the events.
    public init(
        in window: Win32Window,
        options: Options,
        allowsNavigation: @escaping @Sendable (String) -> Bool,
        receive: @escaping @MainActor (Event) -> Void
    ) {
        self.window = window
        self.receive = receive
        guard let pointer = window.pointer else {
            return
        }
        let context = Context(allowsNavigation: allowsNavigation)
        context.control = self
        let reference = Unmanaged.passRetained(context)
        let texts = Texts()
        native = withExtendedLifetime(texts) {
            var native = WLWebViewOptions(
                dataFolder: texts.add(options.dataFolder),
                servedURLs: texts.add(options.servedURLs),
                drawsBackground: options.drawsBackground
            )
            var handlers = WLWebViewHandlers(
                receive: receiveWebViewEvent,
                allowsNavigation: allowsWebViewNavigation,
                release: releaseWebView
            )
            return WLWebViewCreate(pointer, &native, &handlers, reference.toOpaque())
        }
        if native == nil {
            reference.release()
        }
    }

    /// Loads a page.
    ///
    /// - Parameters:
    ///   - url: The page's URL.
    ///   - script: The script that runs in every frame of the page before any of its own, or `nil` for none.
    public func load(_ url: String, script: String?) {
        guard let pointer else {
            return
        }
        page += 1
        let texts = Texts()
        withExtendedLifetime(texts) {
            WLWebViewLoad(pointer, texts.add(url), texts.add(script), page)
        }
    }

    /// Sends the page a message.
    ///
    /// - Parameter json: The message, in JSON.
    public func post(json: String) {
        if let pointer {
            json.withUTF16Text { WLWebViewPostMessage(pointer, $0) }
        }
    }

    /// Runs a script in the page.
    ///
    /// - Parameters:
    ///   - script: The script.
    ///   - completion: The function that receives the script's result, in JSON, or `nil` if there's none. It's always
    /// called, once.
    public func execute(_ script: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        guard let pointer else {
            onMainActor { completion(nil) }
            return
        }
        let context = Unmanaged.passRetained(Completion(completion)).toOpaque()
        script.withUTF16Text { WLWebViewExecuteScript(pointer, $0, finishScript, context) }
    }

    /// A command that edits the page.
    public enum EditCommand: Sendable {
        case undo
        case redo
        case cut
        case copy
        case paste
        case delete
        case selectAll

        /// The layer's form of the command.
        var native: WLEditCommand {
            switch self {
            case .undo: .undo
            case .redo: .redo
            case .cut: .cut
            case .copy: .copy
            case .paste: .paste
            case .delete: .delete
            case .selectAll: .selectAll
            }
        }
    }

    /// Has the page do an edit command as if the user pressed its key, such as Ctrl+C to copy: the page receives the
    /// key, and the webview does the command, unless the page prevents it.
    ///
    /// - Parameter command: The command.
    public func performEdit(_ command: EditCommand) {
        if let pointer {
            WLWebViewPerformEdit(pointer, command.native)
        }
    }

    /// Answers whether the page may go to a URL, on the windows' thread.
    fileprivate nonisolated static func allows(_ url: String, context: UnsafeMutableRawPointer) -> Bool {
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().allowsNavigation(url)
    }

    /// The layer's webview no longer exists.
    fileprivate nonisolated static func release(context: UnsafeMutableRawPointer) {
        Unmanaged<Context>.fromOpaque(context).release()
    }

    /// Takes an event of the layer's, on the windows' thread, and passes it on to the webview.
    fileprivate nonisolated static func receive(_ native: WLWebViewEvent, context: UnsafeMutableRawPointer) {
        guard let event = Event(native) else {
            return
        }
        let context = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
        let page = native.page
        onMainActor {
            context.control?.deliver(event, page: page)
        }
    }

    /// Passes on an event of a page, if it still matters.
    private func deliver(_ event: Event, page: UInt64) {
        guard pointer != nil else {
            return
        }
        switch event {
        case .failed, .resourceRequested, .processFailed:
            receive(event)
        default:
            if page == self.page {
                receive(event)
            }
        }
    }
}

// MARK: - ResourceRequest

/// A request of a page for one of the URLs served. One that isn't answered is left to the browser.
public final class ResourceRequest: Sendable {
    /// The URL.
    public let url: String?
    /// The method, such as `GET`.
    public let method: String?
    /// The `Range` header, such as `bytes=0-1023`, if the request has one.
    public let range: String?
    /// The layer's request, or `nil` once it's answered. Only the main actor uses it, until no one does.
    private nonisolated(unsafe) var pointer: OpaquePointer?

    /// Creates a request from the layer's.
    fileprivate init(_ pointer: OpaquePointer, url: String?, method: String?, range: String?) {
        self.url = url
        self.method = method
        self.range = range
        self.pointer = pointer
    }

    deinit {
        if let pointer {
            WLResourceRequestAbandon(pointer)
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
    public func respond(status: Int, reason: String, headers: [String: String], body: Data) {
        guard let pointer else {
            return
        }
        self.pointer = nil
        let lines = headers.map { "\($0): \($1)" }.joined(separator: "\r\n")
        let texts = Texts()
        withExtendedLifetime(texts) {
            body.withUnsafeBytes { bytes in
                WLResourceRequestRespond(
                    pointer,
                    Int32(clamping: status),
                    texts.add(reason),
                    texts.add(lines),
                    bytes.bindMemory(to: UInt8.self).baseAddress,
                    bytes.count
                )
            }
        }
    }
}

// MARK: - Completion

/// What a call of the layer's passes its result to, once.
final class Completion<Value: Sendable>: Sendable {
    /// Receives the result.
    private let body: @MainActor @Sendable (Value) -> Void

    /// Creates a completion that passes the result to `body`.
    init(_ body: @escaping @MainActor @Sendable (Value) -> Void) {
        self.body = body
    }

    /// Passes a result on.
    func finish(with value: Value) {
        onMainActor { [body] in
            body(value)
        }
    }
}

// MARK: - The layer's events

private extension WebView2Control.Event {
    /// Creates an event from the layer's, or `nil` if it has nothing to say.
    init?(_ native: WLWebViewEvent) {
        let url = String(utf16: native.url)
        switch native.kind {
        case .failed:
            self = .failed(WindowsError(result: native.result))
        case .navigationStarting:
            self = .navigationStarting(
                navigation: native.navigation,
                url: url ?? "",
                current: String(utf16: native.currentURL),
                isAllowed: native.isAllowed
            )
        case .contentLoading:
            self = .contentLoading(navigation: native.navigation, isErrorPage: native.isErrorPage)
        case .navigationCompleted:
            self = .navigationCompleted(
                navigation: native.navigation,
                isSuccess: native.isSuccess,
                isCancelled: native.isCancelled,
                code: Int(native.code)
            )
        case .newWindowRequested:
            self = .newWindowRequested(url: url ?? "")
        case .messageReceived:
            let message = String(utf16: native.text).map { WebView2Control.Message.text($0) }
            self = .messageReceived(message ?? .json(String(utf16: native.json) ?? "nothing"), sender: url)
        case .resourceRequested:
            guard let request = native.request else {
                return nil
            }
            self = .resourceRequested(ResourceRequest(
                request,
                url: url,
                method: String(utf16: native.method),
                range: String(utf16: native.range)
            ))
        case .processFailed:
            self = .processFailed(code: Int(native.code), isPageLost: native.isPageLost)
        case .sourceChanged:
            self = .sourceChanged(url: url)
        }
    }
}

/// Receives the events of the layer's webviews.
private func receiveWebViewEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLWebViewEvent>) {
    WebView2Control.receive(event.pointee, context: context)
}

/// Answers whether the page of a webview of the layer's may go to a URL.
private func allowsWebViewNavigation(_ context: UnsafeMutableRawPointer, _ url: UnsafePointer<UInt16>) -> Bool {
    WebView2Control.allows(String(utf16: url), context: context)
}

/// Releases what a webview of the layer's holds.
private func releaseWebView(_ context: UnsafeMutableRawPointer) {
    WebView2Control.release(context: context)
}

/// Receives the result of a script of the layer's.
private func finishScript(_ context: UnsafeMutableRawPointer, _ json: UnsafePointer<UInt16>?) {
    Unmanaged<Completion<String?>>.fromOpaque(context).takeRetainedValue().finish(with: String(utf16: json))
}
