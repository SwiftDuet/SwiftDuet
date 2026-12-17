import CGTK
import Foundation

// MARK: - WebKitView

/// A WebKitGTK webview, on ``GTKThread``, where it's created and used only.
///
/// It loads its pages, injects `be.js`, carries the bridge's messages, applies the navigation policy, passes the
/// requests to SwiftDuet's scheme on, and sends what happens as ``Event``s to the main actor. Each page that it's told
/// to load has a number, which its events carry, so that those that arrive after another page took its place can be
/// ignored.
///
/// WebKitGTK's messages from a page don't say which frame sent them, and any frame can reach the handlers that the page
/// can. So the handler of SwiftDuet's messages exists only in a script world of SwiftDuet's own, where a script of the
/// main frame passes on what `be.js` sends it through an event of the document, which a frame of another origin can't
/// reach.
///
/// Its navigation decisions don't say which frame navigates either. So a link or a form that leads to another origin is
/// taken for one of the main frame, and opened in the system, while any other navigation to another origin is allowed
/// until its response arrives, which says whether it's the main frame's page, and then cancelled if it is. A navigation
/// that reaches the page's callback is cancelled at once, whichever frame it's of.
final class WebKitView: @unchecked Sendable {
    /// What happens in the webview.
    enum Event: Sendable {
        /// A document of the page started loading in the main frame.
        case started(page: Int)
        /// A load of the main frame failed, before its document replaced the last one if `isProvisional`.
        case failed(page: Int, isProvisional: Bool)
        /// The main frame's document finished loading.
        case finished(page: Int)
        /// The main frame sent a message to the backend.
        case message(page: Int, Message)
        /// The page asked SwiftDuet's scheme for a resource.
        case request(page: Int, SchemeRequest)
        /// A URL should open in the system's browser or mail client.
        case openExternally(URL)
        /// Something was ignored, for the reason given.
        case ignored(String)
        /// The page's process ended.
        case terminated(page: Int)
        /// The address of the main frame's page changed, to a URL or to none.
        case location(page: Int, URL?)
        /// A navigation reached the page's callback, and was cancelled.
        case callback(page: Int, URL)
    }

    /// A message from the page.
    enum Message: Sendable {
        /// JSON text, as `be.js` sends it.
        case text(String)
        /// Something else, as JSON, which isn't a valid message.
        case other(String)
    }

    /// An argument of a function that runs in the page.
    enum Argument: Sendable {
        case number(Double)
        case text(String)
    }

    /// The name of SwiftDuet's script world, where the handler of its messages is.
    private static let world = "SwiftDuet"
    /// The name of the handler of SwiftDuet's messages.
    private static let handlerName = "be"
    /// The document's events between `be.js` and the script that passes on its messages: one that carries a message,
    /// one with which `be.js` asks whether that script is there, and one with which the script says that it is.
    private static let messageEvent = "swiftduet-message"
    private static let connectEvent = "swiftduet-connect"
    private static let readyEvent = "swiftduet-ready"

    /// The views, by the address of WebKit's view, so that the requests to the scheme find theirs.
    private nonisolated(unsafe) static var views: [UnsafeMutableRawPointer: WebKitView] = [:]

    /// WebKit's view, to which the object keeps a reference until it's torn down.
    let view: UnsafeMutablePointer<WebKitWebView>
    /// Holds the scripts and the handler of SwiftDuet's messages.
    private let contentManager: OpaquePointer
    /// Sends the webview's events to the main actor.
    private let send: @Sendable (Event) -> Void
    /// Receives WebKit's signals.
    private lazy var signals = SignalReceiver(self)
    /// What the current page's navigations may do, and its origin, the only one allowed to talk to the backend, or
    /// `nil` before the first page.
    private var rules: NavigationPolicy.Rules?
    /// The number of the current page.
    private var page = 0
    /// Whether the load in course failed, so that it doesn't count as the page's.
    private var hasFailed = false
    /// Whether the webview was torn down.
    private var isTornDown = false

    /// WebKit's view, as a widget.
    var widget: UnsafeMutablePointer<GtkWidget> {
        gObject(view)
    }

    /// The view whose WebKit view is at an address, if there's one.
    static func view(at address: UnsafeMutableRawPointer) -> WebKitView? {
        views[address]
    }

    /// Creates the webview, on GTK's thread, drawing a background under the page or not, sharing the web process of
    /// `related` if it's given, and sending its events with `send`.
    init(drawsBackground: Bool, relatedTo related: WebKitView?, send: @escaping @Sendable (Event) -> Void) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a webview must be created on GTK's thread")
        self.send = send
        // Before the first webview, whose process learns the scheme's rules when it starts.
        SchemeRequest.registerScheme()
        let new = if let related { Self.newView(relatedTo: related.view) } else { webkit_web_view_new() }
        guard let widget = new else {
            preconditionFailure("SwiftDuet: could not create a webview")
        }
        g_object_ref_sink(widget)
        view = gObject(widget)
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
        if !drawsBackground {
            var clear = GdkRGBA(red: 0, green: 0, blue: 0, alpha: 0)
            webkit_web_view_set_background_color(view, &clear)
        }
    }

    /// A new WebKit view, with a floating reference, that shares the web process of `related`, as WebKitGTK's
    /// `related-view` does, or `nil` if it can't be made.
    ///
    /// WebKit needs the related view only while it makes the new one: the process stays as long as a page uses it.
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

    /// How `be.js` sends messages to the script that passes them on, and receives those of ``deliver(_:)``.
    ///
    /// WebKit doesn't say in which order it runs the scripts of different worlds, so `be.js` keeps its messages until
    /// that script says it's there, which it does when it starts and when `be.js` asks. The events are dispatched with
    /// the functions that the page had when `be.js` started, before any of its scripts.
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
    """#

    /// The script, in SwiftDuet's world of the main frame, that passes on to its handler what `be.js` sends.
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

    /// Stops loading and disconnects everything, so nothing is sent afterwards.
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

    /// Loads a page from a URL, whose navigations follow `rules`, as the page numbered `page`, with `be.js` and the
    /// bridge or without them.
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

    /// Injects a script at the start of the main frame's documents, in a script world or in the page's.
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

    /// Does an editing command in the page, such as `Copy`.
    func performEdit(_ command: String) {
        guard !isTornDown else {
            return
        }
        webkit_web_view_execute_editing_command(view, command)
    }

    /// Sets the opacity with which GTK draws the webview, from 0 to 1.
    func setOpacity(_ opacity: Double) {
        guard !isTornDown else {
            return
        }
        gtk_widget_set_opacity(widget, opacity)
    }

    /// Prints the backgrounds of the page, its colours and images, or leaves them out.
    func setPrintsBackgrounds(_ prints: Bool) {
        webkit_settings_set_print_backgrounds(webkit_web_view_get_settings(view), prints ? 1 : 0)
    }

    /// Sends a message to the page's `be.js`.
    func deliver(_ message: String) {
        call("__swiftDuetReceive(message)", arguments: ["message": .text(message)]) { _ in
        }
    }

    /// Runs a script in the page's world of the main frame, without its result.
    func evaluate(_ script: String) {
        guard !isTornDown else {
            return
        }
        webkit_web_view_evaluate_javascript(view, script, -1, nil, nil, nil, nil, nil)
    }

    /// Runs the body of an asynchronous JavaScript function in the page's world of the main frame, with the given
    /// arguments, and passes on its result as JSON, or `nil` if it failed.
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
            handleScriptResult,
            box.retainedData()
        )
    }

    /// Sends a message from the page, if the main frame's page is of the page's origin.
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

    /// Sends a request of the page to SwiftDuet's scheme.
    func received(_ request: SchemeRequest) {
        send(.request(page: page, request))
    }

    // MARK: Navigation

    /// Decides a navigation, or a new window, by ``NavigationPolicy``, or leaves it to WebKit. Returns whether it
    /// decided. A navigation that reaches the page's callback is intercepted whatever its frame, which WebKitGTK
    /// doesn't say.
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
            // Only a link or a form is taken for the main frame's at once; the others wait for their response.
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

    /// Carries out a navigation decision: allows the navigation, or cancels it and has the URL opened in the system, or
    /// given to the window if it reached the page's callback, or says why it was ignored.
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

    /// Sends the start and the end of a load of the main frame.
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

    /// Sends that the page's process ended.
    fileprivate func processTerminated() {
        send(.terminated(page: page))
    }

    /// Sends the new address of the main frame's page.
    fileprivate func uriChanged() {
        guard !isTornDown else {
            return
        }
        let url = webkit_web_view_get_uri(view).flatMap { URL(string: String(cString: $0)) }
        send(.location(page: page, url))
    }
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

/// `WebKitWebView::load-failed`. It's handled, so WebKit doesn't show its page about the error.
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

/// The `GAsyncReadyCallback` of `webkit_web_view_call_async_javascript_function`.
private func handleScriptResult(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}
