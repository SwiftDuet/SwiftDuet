import CGTK
import Foundation
import Synchronization

// MARK: - SchemeRequest

/// A WebKitGTK URI scheme request for SwiftDuet's custom scheme, answered asynchronously by the main actor and
/// completed back on GTK's thread.
///
/// Constructed on GTK's thread while capturing request metadata and retaining the `WebKitURISchemeRequest`. If
/// deallocated unanswered, it automatically finishes the request as cancelled so WebKit does not hang waiting for a
/// response.
final class SchemeRequest: @unchecked Sendable {
    /// Requested URL, or `nil` if unparseable.
    let url: URL?
    /// HTTP method (e.g. `GET`).
    let method: String?
    /// `Range` header value, if present.
    let range: String?
    /// Retained `WebKitURISchemeRequest` pointer.
    private let request: OpaquePointer
    /// Ensures the scheme request is finished at most once.
    private let isAnswered = Mutex(false)

    /// Captures metadata from `request` and retains it on GTK's thread.
    init(_ request: OpaquePointer) {
        g_object_ref(UnsafeMutableRawPointer(request))
        self.request = request
        url = webkit_uri_scheme_request_get_uri(request).flatMap { URL(string: String(cString: $0)) }
        method = webkit_uri_scheme_request_get_http_method(request).map { String(cString: $0) }
        let headers = webkit_uri_scheme_request_get_http_headers(request)
        range = headers.flatMap { soup_message_headers_get_one($0, "Range") }.map { String(cString: $0) }
    }

    /// Cancels the request if unanswered and releases the underlying WebKit reference on GTK's thread.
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

    /// Atomically marks the request as answered, returning `true` on the first call only.
    private func takeAnswer() -> Bool {
        isAnswered.withLock { isAnswered in
            defer { isAnswered = true }
            return !isAnswered
        }
    }

    /// Completes the scheme request with `response` on GTK's thread (no-op if already answered).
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
        // Ownership of `headers` transfers to `answer`.
        webkit_uri_scheme_response_set_http_headers(answer, headers)
        webkit_uri_scheme_request_finish_with_response(request, answer)
        g_object_unref(UnsafeMutableRawPointer(answer))
    }

    /// Cancels the scheme request on GTK's thread (no-op if already answered).
    func cancel() {
        if takeAnswer() {
            Self.cancel(request)
        }
    }

    /// Finishes `request` with a `G_IO_ERROR_CANCELLED` error.
    private static func cancel(_ request: OpaquePointer) {
        let error = g_error_new_literal(g_io_error_quark(), Int32(G_IO_ERROR_CANCELLED.rawValue), "cancelled")
        webkit_uri_scheme_request_finish_error(request, error)
        g_error_free(error)
    }

    // MARK: Scheme registration

    /// Registers SwiftDuet's custom scheme on WebKit's default web context once on GTK's thread before any page loads.
    ///
    /// The scheme is marked secure and CORS-enabled so `fetch()` and ES modules behave as on an `https` origin. Because
    /// WebKitGTK registers a single handler per context, ``handleSchemeRequest(_:_:)`` routes each incoming request to
    /// its originating ``WebKitView``.
    static func registerScheme() {
        _ = isRegistered
    }

    /// One-time scheme registration guard.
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

// MARK: - SchemeRequest + AnswerableRequest

extension SchemeRequest: AnswerableRequest {
    /// Finishes the request with `response` on the GTK thread.
    func answer(with response: SchemeResponse) {
        GTKThread.post(to: self) { $0.respond(with: response) }
    }

    /// Cancels the request on the GTK thread.
    func abandon() {
        GTKThread.post(to: self) { $0.cancel() }
    }
}

/// C `WebKitURISchemeRequestCallback` dispatching custom-scheme requests on GTK's thread.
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
