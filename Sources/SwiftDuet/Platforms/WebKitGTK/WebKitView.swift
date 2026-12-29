import CGTK
import Foundation

// MARK: - WebKitView

/// GTK-thread wrapper around `WebKitWebView`; created and accessed exclusively on ``GTKThread``.
///
/// Loads pages, injects `be.js`, forwards bridge messages, enforces ``NavigationPolicy``, routes custom-scheme
/// requests, and reports events to the main actor tagged with a monotonic page sequence number so stale events from
/// superseded pages can be ignored.
///
/// Because WebKitGTK script message handlers are accessible to all frames and do not identify the sending frame,
/// SwiftDuet registers its message handler inside a dedicated isolated script world (`"SwiftDuet"`). A forwarder script
/// injected only into the main frame relays `be.js` messages over DOM events that cross-origin frames cannot access.
///
/// Likewise, `decide-policy` does not identify the target frame for navigation actions, so link clicks and form
/// submissions to other origins are treated as main-frame navigations and opened externally; other cross-origin
/// navigations are deferred until `WEBKIT_POLICY_DECISION_TYPE_RESPONSE`, which exposes whether the target is the main
/// frame. Navigations matching the page's callback URL are intercepted immediately regardless of frame.
final class WebKitView: @unchecked Sendable {
    /// Events emitted by the webview.
    enum Event: Sendable {
        /// Main-frame document load started.
        case started(page: Int)
        /// Main-frame load failed (`isProvisional` is `true` if it failed before committing a new document).
        case failed(page: Int, isProvisional: Bool)
        /// Main-frame document finished loading.
        case finished(page: Int)
        /// Main frame posted a bridge message.
        case message(page: Int, Message)
        /// Page requested a resource on SwiftDuet's custom scheme.
        case request(page: Int, SchemeRequest)
        /// Navigation should open in the system browser or mail client.
        case openExternally(URL)
        /// Navigation or message was ignored, with a diagnostic reason.
        case ignored(String)
        /// Web content process terminated unexpectedly.
        case terminated(page: Int)
        /// Main-frame URL changed.
        case location(page: Int, URL?)
        /// Navigation hit the page's callback URL and was cancelled.
        case callback(page: Int, URL)
    }

    /// Decoded message payload from JavaScript.
    enum Message: Sendable {
        /// Valid JSON string from `be.js`.
        case text(String)
        /// Non-string value serialised as JSON.
        case other(String)
    }

    /// Argument passed to `call(_:arguments:completion:)`.
    enum Argument: Sendable {
        case number(Double)
        case text(String)
    }

    /// Isolated WebKit script world hosting the bridge message handler.
    private static let world = "SwiftDuet"
    /// Script message handler name registered in `world`.
    private static let handlerName = "be"
    /// Internal DOM event names bridging `be.js` in the page world with the forwarder in `world`.
    private static let messageEvent = "swiftduet-message"
    private static let connectEvent = "swiftduet-connect"
    private static let readyEvent = "swiftduet-ready"

    /// Registry mapping `WebKitWebView` pointers to their ``WebKitView`` wrappers for custom-scheme routing.
    private nonisolated(unsafe) static var views: [UnsafeMutableRawPointer: WebKitView] = [:]

    /// Retained `WebKitWebView` pointer, released on `tearDown()`.
    let view: UnsafeMutablePointer<WebKitWebView>
    /// `WebKitUserContentManager` managing injected scripts and message handlers.
    private let contentManager: OpaquePointer
    /// Main-actor event callback.
    private let send: @Sendable (Event) -> Void
    /// GLib signal connection manager.
    private lazy var signals = SignalReceiver(self)
    /// Active page's navigation rules and allowed bridge origin, or `nil` before the first load.
    private var rules: NavigationPolicy.Rules?
    /// Current page sequence number.
    private var page = 0
    /// Whether the current load failed (suppresses a subsequent `WEBKIT_LOAD_FINISHED` emission).
    private var hasFailed = false
    /// Whether `tearDown()` has already run.
    private var isTornDown = false

    /// `view` cast to `GtkWidget *`.
    var widget: UnsafeMutablePointer<GtkWidget> {
        gObject(view)
    }

    /// Looks up the ``WebKitView`` owning `address`, if still active.
    static func view(at address: UnsafeMutableRawPointer) -> WebKitView? {
        views[address]
    }

    /// Creates a `WebKitWebView` on ``GTKThread``, optionally transparent or with an opaque `backgroundColor` instead
    /// of white, inspectable with Web Inspector or not, and/or sharing a web process with `related`. Without `related`,
    /// it takes the one prewarmed when the application launched, if it's still there.
    init(
        drawsBackground: Bool,
        backgroundColor: Color? = nil,
        isInspectable: Bool = false,
        relatedTo related: WebKitView?,
        send: @escaping @Sendable (Event) -> Void
    ) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a webview must be created on GTK's thread")
        self.send = send
        view = if let related { Self.makeView(relatedTo: related.view) } else { Self.takeSpare() ?? Self.makeView() }
        let widget: UnsafeMutablePointer<GtkWidget> = gObject(view)
        guard let contentManager = webkit_web_view_get_user_content_manager(view) else {
            preconditionFailure("SwiftDuet: a webview has no user content manager")
        }
        self.contentManager = contentManager
        Self.views[UnsafeMutableRawPointer(widget)] = self

        signals.connect(
            UnsafeMutableRawPointer(contentManager),
            "script-message-received::\(Self.handlerName)",
            handleMessage as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void
        )
        webkit_user_content_manager_register_script_message_handler(contentManager, Self.handlerName, Self.world)
        signals.connect(
            widget,
            "decide-policy",
            handlePolicyDecision as @convention(c) (
                gpointer?,
                UnsafeMutablePointer<WebKitPolicyDecision>?,
                WebKitPolicyDecisionType,
                gpointer?
            ) -> gboolean
        )
        signals.connect(
            widget,
            "load-changed",
            handleLoadChange as @convention(c) (gpointer?, WebKitLoadEvent, gpointer?) -> Void
        )
        signals.connect(
            widget,
            "load-failed",
            handleLoadFailure as @convention(c) (
                gpointer?,
                WebKitLoadEvent,
                UnsafePointer<CChar>?,
                UnsafeMutablePointer<GError>?,
                gpointer?
            ) -> gboolean
        )
        signals.connect(
            widget,
            "notify::uri",
            handleURIChange as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
        )
        signals.connect(
            widget,
            "web-process-terminated",
            handleProcessTermination as @convention(c) (gpointer?, WebKitWebProcessTerminationReason, gpointer?) -> Void
        )
        webkit_settings_set_enable_developer_extras(webkit_web_view_get_settings(view), isInspectable ? 1 : 0)
        if !drawsBackground {
            var clear = GdkRGBA(red: 0, green: 0, blue: 0, alpha: 0)
            webkit_web_view_set_background_color(view, &clear)
        }
        else if let channels = backgroundColor?.channelsDouble {
            var color = GdkRGBA(
                red: Float(channels.red),
                green: Float(channels.green),
                blue: Float(channels.blue),
                alpha: 1
            )
            webkit_web_view_set_background_color(view, &color)
        }
    }

    /// Creates a retained `WebKitWebView`, sharing the web process of `related` if it's given.
    private static func makeView(
        relatedTo related: UnsafeMutablePointer<WebKitWebView>? = nil
    ) -> UnsafeMutablePointer<WebKitWebView> {
        // Register the custom scheme before creating the first webview so the web process receives it at startup.
        SchemeRequest.registerScheme()
        _ = keepsNetworkSession
        let new = if let related { newView(relatedTo: related) } else { webkit_web_view_new() }
        guard let widget = new else {
            preconditionFailure("SwiftDuet: could not create a webview")
        }
        g_object_ref_sink(widget)
        return gObject(widget)
    }

    /// Retains WebKit's default network session, once, until the process ends.
    ///
    /// `exit` runs WebKit's static destructors, which release the session, on the main thread. If every webview was
    /// already gone, that would destroy the session's data store, and WebKit aborts when that happens on another thread
    /// than its own, GTK's.
    private static let keepsNetworkSession: Bool = {
        guard let session = webkit_network_session_get_default() else {
            return false
        }
        g_object_ref(UnsafeMutableRawPointer(session))
        return true
    }()

    /// Creates a floating-reference `WebKitWebView` sharing the web process of `related` via `related-view`, or `nil`
    /// on failure.
    ///
    /// `related` only needs to exist during creation; the shared web process remains alive while any page uses it.
    private static func newView(
        relatedTo related: UnsafeMutablePointer<WebKitWebView>
    ) -> UnsafeMutablePointer<GtkWidget>? {
        let type = webkit_web_view_get_type()
        var value = GValue()
        g_value_init(&value, type)
        g_value_set_object(&value, UnsafeMutableRawPointer(related))
        defer { g_value_unset(&value) }
        let object = "related-view".withCString { name in
            var names: [UnsafePointer<CChar>?] = [name]
            return g_object_new_with_properties(type, 1, &names, &value)
        }
        return object.map { gObject(UnsafeMutableRawPointer($0)) }
    }

    // MARK: Prewarming

    /// A `WebKitWebView` made before a window needs it.
    struct Spare {
        /// Retained `WebKitWebView` pointer, whose reference passes to the ``WebKitView`` that takes it.
        let view: UnsafeMutablePointer<WebKitWebView>
        /// GLib source that releases it if no ``WebKitView`` takes it in time.
        let timeout: guint
    }

    /// The webview made by ``prewarm(keepingFor:)`` that no ``WebKitView`` has taken yet.
    private(set) nonisolated(unsafe) static var spare: Spare?

    /// Makes a spare webview on ``GTKThread`` and starts its web process, unless there's already one that no
    /// ``WebKitView`` has taken.
    ///
    /// WebKitGTK starts a web process only when a webview first needs it. A script that does nothing needs it, and,
    /// unlike loading `about:blank`, isn't a navigation: it leaves nothing in the page's history, and no event of it
    /// can reach the ``WebKitView`` that takes the webview.
    ///
    /// If nothing takes it within `seconds`, it's released, so that an application that opens no window when it
    /// launches, such as one that lives in the panel, doesn't keep a web process.
    static func prewarm(keepingFor seconds: TimeInterval = 10) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a webview must be created on GTK's thread")
        guard spare == nil else {
            return
        }
        let view = makeView()
        webkit_web_view_evaluate_javascript(view, "0", -1, nil, nil, nil, nil, nil)
        spare = Spare(view: view, timeout: g_timeout_add(guint(seconds * 1000), handleSpareTimeout, nil))
    }

    /// Returns the spare webview, which is then no longer spare, with its reference, or `nil` if there's none.
    private static func takeSpare() -> UnsafeMutablePointer<WebKitWebView>? {
        guard let spare = spare.take() else {
            return nil
        }
        g_source_remove(spare.timeout)
        return spare.view
    }

    /// Releases the spare webview, and with it its web process, when its time is over.
    fileprivate static func spareTimedOut() {
        if let spare = spare.take() {
            g_object_unref(spare.view)
        }
    }

    // MARK: Scripts

    /// Channel script bridging `be.js` to the isolated forwarder script.
    ///
    /// Because WebKitGTK does not guarantee execution order across script worlds, outgoing messages are buffered until
    /// `forwarder` signals readiness. `EventTarget` methods are captured before page scripts run so page code cannot
    /// tamper with them.
    private static let channel = #"""
    const dispatch = EventTarget.prototype.dispatchEvent;
    const listen = EventTarget.prototype.addEventListener;
    const ChannelEvent = CustomEvent;
    const signal = (name, detail) => dispatch.call(document, new ChannelEvent(name, { detail }));
    const waiting = [];
    let isConnected = false;
    listen.call(document, "\#(readyEvent)", () => {
      if (isConnected) return;
      isConnected = true;
      for (const text of waiting.splice(0)) signal("\#(messageEvent)", text);
    });
    const postMessage = text => {
      if (isConnected) signal("\#(messageEvent)", text);
      else waiting.push(text);
    };
    signal("\#(connectEvent)");
    const connect = receive => {
      Object.defineProperty(window, "__swiftDuetReceive", { value: text => receive(JSON.parse(text)) });
    };
    const postFiles = null;
    """#

    /// Forwarder script running in the isolated `SwiftDuet` world of the main frame to relay `be.js` messages to
    /// WebKit's handler.
    private static let forwarder = #"""
    (() => {
      const handler = window.webkit.messageHandlers.\#(handlerName);
      const ready = () => document.dispatchEvent(new CustomEvent("\#(readyEvent)"));
      document.addEventListener("\#(messageEvent)", event => {
        if (typeof event.detail === "string") handler.postMessage(event.detail);
      });
      document.addEventListener("\#(connectEvent)", ready);
      ready();
    })();
    """#

    /// Stops loading, removes handlers/signals, and releases the `WebKitWebView`.
    func tearDown() {
        guard !isTornDown else {
            return
        }
        isTornDown = true
        webkit_web_view_stop_loading(view)
        webkit_user_content_manager_remove_all_scripts(contentManager)
        webkit_user_content_manager_unregister_script_message_handler(contentManager, Self.handlerName, Self.world)
        signals.disconnect(from: UnsafeMutableRawPointer(contentManager))
        signals.disconnect(from: widget)
        Self.views[UnsafeMutableRawPointer(widget)] = nil
        g_object_unref(widget)
    }

    // MARK: Page

    /// Loads `url` with `rules` and sequence number `page`, optionally injecting `be.js` and the bridge forwarder.
    func load(_ url: URL, rules: NavigationPolicy.Rules, page: Int, hasBridge: Bool) {
        guard !isTornDown else {
            return
        }
        self.rules = rules
        self.page = page
        webkit_user_content_manager_remove_all_scripts(contentManager)
        if hasBridge {
            addScript(Self.forwarder, world: Self.world)
            addScript(BeScript.source(channel: Self.channel), world: nil)
        }
        webkit_web_view_load_uri(view, url.absoluteString)
    }

    /// Injects a document-start script into the main frame in `world` (or the default page world when `nil`).
    private func addScript(_ source: String, world: String?) {
        let frames = WEBKIT_USER_CONTENT_INJECT_TOP_FRAME
        let time = WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START
        let script = if let world {
            webkit_user_script_new_for_world(source, frames, time, world, nil, nil)
        }
        else {
            webkit_user_script_new(source, frames, time, nil, nil)
        }
        webkit_user_content_manager_add_script(contentManager, script)
        webkit_user_script_unref(script)
    }

    /// Executes a WebKit editing command (such as `Copy`).
    func performEdit(_ command: String) {
        guard !isTornDown else {
            return
        }
        webkit_web_view_execute_editing_command(view, command)
    }

    /// Sets widget opacity (`0.0` to `1.0`).
    func setOpacity(_ opacity: Double) {
        guard !isTornDown else {
            return
        }
        gtk_widget_set_opacity(widget, opacity)
    }

    /// Controls whether CSS backgrounds and images are included when printing.
    func setPrintsBackgrounds(_ prints: Bool) {
        webkit_settings_set_print_backgrounds(webkit_web_view_get_settings(view), prints ? 1 : 0)
    }

    /// Delivers a JSON bridge message to `be.js`.
    func deliver(_ message: String) {
        call("__swiftDuetReceive(message)", arguments: ["message": .text(message)]) { _ in
        }
    }

    /// Evaluates `script` in the main frame's page world without awaiting a result.
    func evaluate(_ script: String) {
        guard !isTornDown else {
            return
        }
        webkit_web_view_evaluate_javascript(view, script, -1, nil, nil, nil, nil, nil)
    }

    /// Calls an async JavaScript function `body` in the main frame's page world with `arguments` and passes the JSON
    /// result (or `nil` on failure) to `completion`.
    func call(_ body: String, arguments: [String: Argument], completion: @escaping @Sendable (String?) -> Void) {
        guard !isTornDown else {
            completion(nil)
            return
        }
        let type = g_variant_type_new("a{sv}")
        let builder = g_variant_builder_new(type)
        g_variant_type_free(type)
        for (name, argument) in arguments {
            let value = switch argument {
            case let .number(number): g_variant_new_double(number)
            case let .text(text): g_variant_new_string(text)
            }
            let entry = g_variant_new_dict_entry(g_variant_new_string(name), g_variant_new_variant(value))
            g_variant_builder_add_value(builder, entry)
        }
        let variant = g_variant_builder_end(builder)
        g_variant_builder_unref(builder)
        let view = view
        let box = CallbackBox<OpaquePointer?> { result in
            var error: UnsafeMutablePointer<GError>?
            guard let value = webkit_web_view_call_async_javascript_function_finish(view, result, &error) else {
                SDLogger.swiftDuet.debug("A script could not run in the page: \(takeMessage(of: error) ?? "")")
                completion(nil)
                return
            }
            let json = jsc_value_to_json(value, 0)
            g_object_unref(UnsafeMutableRawPointer(value))
            completion(json.map { String(cString: $0) })
            g_free(json)
        }
        webkit_web_view_call_async_javascript_function(
            view,
            body,
            -1,
            variant,
            nil,
            nil,
            nil,
            handleAsyncResult,
            box.retainedData()
        )
    }

    /// Forwards a message from JavaScript if the main frame's origin matches the page's allowed origin.
    fileprivate func receive(_ value: OpaquePointer?) {
        let current = webkit_web_view_get_uri(view).flatMap { URL(string: String(cString: $0)) }.flatMap { Origin($0) }
        guard let current, current == rules?.origin else {
            let name = current.map { String(describing: $0) } ?? "an unknown origin"
            send(.ignored("ignored a message to the backend from the main frame of \(name)"))
            return
        }
        if let value, jsc_value_is_string(value) != 0, let text = jsc_value_to_string(value) {
            send(.message(page: page, .text(String(cString: text))))
            g_free(text)
            return
        }
        let json = value.flatMap { jsc_value_to_json($0, 0) }
        send(.message(page: page, .other(json.map { String(cString: $0) } ?? "undefined")))
        g_free(json)
    }

    /// Forwards an intercepted custom-scheme request to the main actor.
    func received(_ request: SchemeRequest) {
        send(.request(page: page, request))
    }

    // MARK: Navigation

    /// Evaluates a `decide-policy` request against ``NavigationPolicy``; returns `true` if a decision was applied.
    /// Callback URLs are intercepted regardless of frame because WebKitGTK does not expose the source frame.
    fileprivate func decide(
        _ decision: UnsafeMutablePointer<WebKitPolicyDecision>,
        of type: WebKitPolicyDecisionType
    ) -> Bool {
        guard let rules else {
            return false
        }
        let origin = rules.origin
        switch type {
        case WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION, WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION:
            let action = webkit_navigation_policy_decision_get_navigation_action(gOpaque(decision))
            guard let request = webkit_navigation_action_get_request(action),
                  let url = webkit_uri_request_get_uri(request).flatMap({ URL(string: String(cString: $0)) }) else {
                webkit_policy_decision_ignore(decision)
                return true
            }
            if let callback = rules.callback, NavigationPolicy.reaches(url, callback: callback) {
                apply(.intercept, to: url, decision: decision)
                return true
            }
            if type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION {
                apply(NavigationPolicy.decide(url, target: .newWindow, rules: rules), to: url, decision: decision)
                return true
            }
            guard Origin(url) != origin else {
                return false
            }
            // Only link clicks and form submissions are assumed to target the main frame immediately; other navigations
            // wait until `WEBKIT_POLICY_DECISION_TYPE_RESPONSE` reveals whether they are main-frame requests.
            switch webkit_navigation_action_get_navigation_type(action) {
            case WEBKIT_NAVIGATION_TYPE_LINK_CLICKED, WEBKIT_NAVIGATION_TYPE_FORM_SUBMITTED,
                 WEBKIT_NAVIGATION_TYPE_FORM_RESUBMITTED:
                apply(NavigationPolicy.decide(url, target: .mainFrame, rules: rules), to: url, decision: decision)
                return true
            default:
                return false
            }
        case WEBKIT_POLICY_DECISION_TYPE_RESPONSE:
            guard webkit_response_policy_decision_is_main_frame_main_resource(gOpaque(decision)) != 0,
                  let request = webkit_response_policy_decision_get_request(gOpaque(decision)),
                  let url = webkit_uri_request_get_uri(request).flatMap({ URL(string: String(cString: $0)) }),
                  Origin(url) != origin else {
                return false
            }
            apply(NavigationPolicy.decide(url, target: .mainFrame, rules: rules), to: url, decision: decision)
            return true
        default:
            return false
        }
    }

    /// Applies a ``NavigationPolicy/Decision`` to `policy` (allowing, ignoring, opening externally, or intercepting).
    private func apply(
        _ decision: NavigationPolicy.Decision,
        to url: URL,
        decision policy: UnsafeMutablePointer<WebKitPolicyDecision>
    ) {
        switch decision {
        case .allow:
            webkit_policy_decision_use(policy)
        case .openExternally:
            webkit_policy_decision_ignore(policy)
            send(.openExternally(url))
        case let .ignore(reason):
            webkit_policy_decision_ignore(policy)
            send(.ignored(reason))
        case .intercept:
            webkit_policy_decision_ignore(policy)
            send(.callback(page: page, url))
        }
    }

    /// Emits load start and completion events for the main frame.
    fileprivate func loadChanged(_ event: WebKitLoadEvent) {
        switch event {
        case WEBKIT_LOAD_STARTED:
            hasFailed = false
            send(.started(page: page))
        case WEBKIT_LOAD_FINISHED:
            if !hasFailed {
                send(.finished(page: page))
            }
        default:
            break
        }
    }

    /// Sends that a load failed, and why, unless it was cancelled. A load that fails before it commits, after it
    /// started or was redirected, is provisional: the last document is still there.
    fileprivate func loadFailed(_ event: WebKitLoadEvent, error: UnsafeMutablePointer<GError>?) {
        hasFailed = true
        send(.failed(page: page, isProvisional: event == WEBKIT_LOAD_STARTED || event == WEBKIT_LOAD_REDIRECTED))
        guard let error else {
            return
        }
        let domain = error.pointee.domain
        let code = error.pointee.code
        let isCancelled = domain == webkit_network_error_quark()
            && code == Int32(WEBKIT_NETWORK_ERROR_CANCELLED.rawValue)
        let isPolicy = domain == webkit_policy_error_quark()
            && code == Int32(WEBKIT_POLICY_ERROR_FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE.rawValue)
        if !isCancelled, !isPolicy {
            let message = error.pointee.message.map { String(cString: $0) } ?? "unknown error"
            send(.ignored("the page could not be loaded: \(message)"))
        }
    }

    /// Emits a content process termination event.
    fileprivate func processTerminated() {
        send(.terminated(page: page))
    }

    /// Emits the updated main-frame URL.
    fileprivate func uriChanged() {
        guard !isTornDown else {
            return
        }
        let url = webkit_web_view_get_uri(view).flatMap { URL(string: String(cString: $0)) }
        send(.location(page: page, url))
    }
}

// MARK: - Spare webview

/// The `GSourceFunc` that releases the spare webview, once.
private func handleSpareTimeout(_ data: gpointer?) -> gboolean {
    WebKitView.spareTimedOut()
    return 0
}

// MARK: - Signal handlers

/// `WebKitUserContentManager::script-message-received::be`.
private func handleMessage(_ manager: gpointer?, _ value: OpaquePointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: WebKitView.self)?.receive(value)
}

/// `WebKitWebView::decide-policy`.
private func handlePolicyDecision(
    _ view: gpointer?,
    _ decision: UnsafeMutablePointer<WebKitPolicyDecision>?,
    _ type: WebKitPolicyDecisionType,
    _ data: gpointer?
) -> gboolean {
    guard let decision, let webView = SignalReceiver.object(from: data, as: WebKitView.self) else {
        return 0
    }
    return webView.decide(decision, of: type) ? 1 : 0
}

/// `WebKitWebView::load-changed`.
private func handleLoadChange(_ view: gpointer?, _ event: WebKitLoadEvent, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: WebKitView.self)?.loadChanged(event)
}

/// Signal handler for `WebKitWebView::load-failed`; returns `1` to suppress WebKit's built-in error page.
private func handleLoadFailure(
    _ view: gpointer?,
    _ event: WebKitLoadEvent,
    _ uri: UnsafePointer<CChar>?,
    _ error: UnsafeMutablePointer<GError>?,
    _ data: gpointer?
) -> gboolean {
    SignalReceiver.object(from: data, as: WebKitView.self)?.loadFailed(event, error: error)
    return 1
}

/// `notify::uri` of `WebKitWebView`.
private func handleURIChange(_ view: gpointer?, _ property: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: WebKitView.self)?.uriChanged()
}

/// `WebKitWebView::web-process-terminated`.
private func handleProcessTermination(
    _ view: gpointer?,
    _ reason: WebKitWebProcessTerminationReason,
    _ data: gpointer?
) {
    SignalReceiver.object(from: data, as: WebKitView.self)?.processTerminated()
}
