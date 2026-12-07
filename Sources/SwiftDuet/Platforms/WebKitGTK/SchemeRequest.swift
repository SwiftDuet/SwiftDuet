import CGTK
import Foundation
import Synchronization

// MARK: - SchemeRequest

/// A request of WebKit's to SwiftDuet's scheme, which the main actor answers, later, through GTK's thread.
///
/// It's made on GTK's thread, which reads what the answer depends on, and keeps a reference to WebKit's request until
/// it's released. A request that is released without an answer is ended as cancelled, so WebKit doesn't wait for it.
final class SchemeRequest: @unchecked Sendable {
    /// The request's URL, or `nil` if it can't be read.
    let url: URL?
    /// The request's method, such as `GET`.
    let method: String?
    /// The request's `Range` header, or `nil` if it has none.
    let range: String?
    /// WebKit's request.
    private let request: OpaquePointer
    /// Whether the request was answered.
    private let isAnswered = Mutex(false)

    /// Reads a request of WebKit's, on GTK's thread, and keeps a reference to it.
    init(_ request: OpaquePointer) {
        g_object_ref(UnsafeMutableRawPointer(request))
        self.request = request
        url = webkit_uri_scheme_request_get_uri(request).flatMap { URL(string: String(cString: $0)) }
        method = webkit_uri_scheme_request_get_http_method(request).map { String(cString: $0) }
        let headers = webkit_uri_scheme_request_get_http_headers(request)
        range = headers.flatMap { soup_message_headers_get_one($0, "Range") }.map { String(cString: $0) }
    }

    /// Ends the request as cancelled, if it wasn't answered, and releases WebKit's request, on GTK's thread.
    deinit {
        let address = Int(bitPattern: request)
        let isAnswered = isAnswered.withLock { $0 }
        GTKThread.post {
            guard let request = OpaquePointer(bitPattern: address) else {
                return
            }
            if !isAnswered {
                Self.cancel(request)
            }
            g_object_unref(UnsafeMutableRawPointer(request))
        }
    }

    /// Whether this is the first answer, which marks the request answered.
    private func takeAnswer() -> Bool {
        isAnswered.withLock { isAnswered in
            defer { isAnswered = true }
            return !isAnswered
        }
    }

    /// Answers the request, on GTK's thread, unless it was answered.
    func respond(with response: SchemeResponse) {
        guard takeAnswer() else {
            return
        }
        let bytes = response.body.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        let stream = g_memory_input_stream_new_from_bytes(bytes)
        g_bytes_unref(bytes)
        defer { g_object_unref(stream) }
        guard let answer = webkit_uri_scheme_response_new(stream, gint64(response.body.count)) else {
            Self.cancel(request)
            return
        }
        webkit_uri_scheme_response_set_status(answer, guint(response.statusCode), response.reason)
        if let contentType = response.headers.first(where: { $0.key.lowercased() == "content-type" })?.value {
            webkit_uri_scheme_response_set_content_type(answer, contentType)
        }
        let headers = soup_message_headers_new(SOUP_MESSAGE_HEADERS_RESPONSE)
        for (name, value) in response.headers {
            soup_message_headers_append(headers, name, value)
        }
        // The response takes the headers.
        webkit_uri_scheme_response_set_http_headers(answer, headers)
        webkit_uri_scheme_request_finish_with_response(request, answer)
        g_object_unref(UnsafeMutableRawPointer(answer))
    }

    /// Ends the request as cancelled, on GTK's thread, unless it was answered.
    func cancel() {
        if takeAnswer() {
            Self.cancel(request)
        }
    }

    /// Ends one of WebKit's requests with an error, as a cancelled one.
    private static func cancel(_ request: OpaquePointer) {
        let error = g_error_new_literal(g_io_error_quark(), Int32(G_IO_ERROR_CANCELLED.rawValue), "cancelled")
        webkit_uri_scheme_request_finish_error(request, error)
        g_error_free(error)
    }

    // MARK: The scheme

    /// Serves SwiftDuet's scheme in WebKit's default context, on GTK's thread, the first time it's called, before any
    /// page loads.
    ///
    /// The scheme is secure, as `https` is, so that pages have what the web keeps for secure origins, and allows
    /// cross-origin requests, so that `fetch()` and ES modules work on it. WebKitGTK serves a scheme for every webview
    /// of a context, with one function, so each request goes to the ``WebKitView`` that made it.
    static func registerScheme() {
        _ = isRegistered
    }

    /// Whether the scheme is served.
    private static let isRegistered: Bool = {
        guard let context = webkit_web_context_get_default() else {
            preconditionFailure("SwiftDuet: WebKit has no default context")
        }
        let scheme = Origin.app.scheme
        webkit_web_context_register_uri_scheme(context, scheme, handleSchemeRequest, nil, nil)
        let security = webkit_web_context_get_security_manager(context)
        webkit_security_manager_register_uri_scheme_as_secure(security, scheme)
        webkit_security_manager_register_uri_scheme_as_cors_enabled(security, scheme)
        return true
    }()
}

/// The `WebKitURISchemeRequestCallback` of SwiftDuet's scheme, on GTK's thread.
private func handleSchemeRequest(_ request: OpaquePointer?, _ data: gpointer?) {
    guard let request else {
        return
    }
    let schemeRequest = SchemeRequest(request)
    let view = webkit_uri_scheme_request_get_web_view(request).flatMap {
        WebKitView.view(at: UnsafeMutableRawPointer($0))
    }
    if let view {
        view.received(schemeRequest)
    }
    else {
        schemeRequest.cancel()
    }
}
