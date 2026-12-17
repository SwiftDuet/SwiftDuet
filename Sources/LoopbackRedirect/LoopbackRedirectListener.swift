import Foundation

// MARK: - LoopbackRedirectListener

/// A minimal HTTP server bound to the loopback address that waits for the browser to deliver a single redirect, such as
/// an OAuth callback after sign-in.
///
/// Following RFC 8252 (*OAuth 2.0 for Native Apps*), a desktop app opens the provider's sign-in page in the system
/// browser and receives the result via a redirect to an ephemeral port on `http://127.0.0.1:<port>/`, which is the only
/// redirect style accepted by some providers such as Google. The listener handles only that transport step: it has no
/// knowledge of OAuth and simply returns the requested URL, including the provider's query parameters.
///
/// Create the listener first so the OS allocates an available port, pass ``redirectURI`` to the provider, open the
/// sign-in page in the browser, and await the redirect:
///
/// ```swift
/// let listener = try LoopbackRedirectListener()
/// let signIn = authorizationURL(redirectURI: listener.redirectURI)
/// Desktop.shared.openExternally(signIn)
/// let redirect = try await listener.waitForRedirect(
///     respondingWith: "<p>You can close this tab and return to the application.</p>",
///     timeout: 300
/// )
/// // redirect is http://127.0.0.1:<port>/?code=…&state=…
/// ```
///
/// A listener is single-use and non-copyable: awaiting it consumes the listener and closes its socket however the wait
/// ends, preventing reuse or accidental capture in escaping closures. Create the listener directly inside the `Task`
/// that awaits it:
///
/// ```swift
/// waiting = Task {
///     let listener = try LoopbackRedirectListener()
///     redirectURI = listener.redirectURI
///     return try await listener.waitForRedirect(respondingWith: page, timeout: 300)
/// }
/// ```
///
/// If a listener is never awaited, its socket closes when it leaves scope.
///
/// Only local connections from this machine are accepted. Unrelated requests—such as the browser's automatic
/// `/favicon.ico` probe—receive `404 Not Found` while the listener continues waiting.
public struct LoopbackRedirectListener: ~Copyable, Sendable {
    /// The full redirect URL (`http://127.0.0.1:<port><path>`) to register with the provider.
    ///
    /// Supply this exact URL in both the authorisation request and the subsequent token exchange request.
    public let redirectURI: URL

    /// The expected request path for the redirect.
    private let path: String
    /// The loopback listening socket, closed when the listener is consumed or deallocated.
    private let socket: Socket

    /// Binds a listening socket to `127.0.0.1` on an OS-assigned ephemeral port.
    ///
    /// The socket starts listening immediately so the browser can connect as soon as the provider redirects.
    ///
    /// - Parameter path: The path component of ``redirectURI``, beginning with `/`. Defaults to `/`.
    /// - Throws: ``LoopbackRedirectError/socketFailed(_:)`` if creating or binding the socket fails.
    public init(path: String = "/") throws(LoopbackRedirectError) {
        let socket = try Socket.listeningOnLoopback()
        let port = try socket.port()
        self.socket = socket
        self.path = path
        redirectURI = URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    /// Waits for a `GET` request to the redirect path, responds with `page`, and returns the full requested URL.
    ///
    /// Only the first request on each accepted connection is inspected: a `GET` matching the redirect path completes
    /// the wait, while other requests receive an error response and listening continues. The HTML `page` is displayed
    /// in the browser tab once the redirect has been captured (typically telling the user they may close the tab).
    ///
    /// The wait stops with `CancellationError` if the task is cancelled, or ``LoopbackRedirectError/timedOut`` if the
    /// timeout elapses. Consuming the listener closes its socket regardless of outcome so it cannot be reused.
    /// Non-blocking polling with short sleeps keeps the wait off Swift's cooperative thread pool and safe to run on the
    /// main actor.
    ///
    /// - Parameters:
    ///   - page: The HTML body returned to the browser once the redirect arrives.
    ///   - timeout: Maximum wait duration in seconds.
    /// - Returns: The requested URL combining ``redirectURI``'s scheme, host, and port with the request's path and
    /// query, such as `http://127.0.0.1:49152/?code=4/0Ab…&state=af0ifjsldkj`.
    /// - Throws: ``LoopbackRedirectError/timedOut`` on timeout, or `CancellationError` if cancelled.
    public consuming func waitForRedirect(respondingWith page: String, timeout: TimeInterval) async throws -> URL {
        let deadline = Self.now + timeout
        while true {
            // 1. Wait for a connection, asking again every few milliseconds, until the deadline or a cancellation.
            try await Self.wait(until: deadline) { socket.isReadable }
            guard let connection = socket.acceptConnection() else {
                continue
            }

            // 2. Read the head of its request. A connection that sends nothing in time is dropped, and closes at the
            // end of the iteration, as every connection does.
            guard let head = try await Self.readHead(of: connection, until: min(deadline, Self.now + 5)) else {
                continue
            }

            // 3. Answer it. Only a GET of the redirect URI's path is the redirect.
            guard let (method, target) = Self.requestLine(of: head) else {
                connection.sendAll(Self.response(status: "400 Bad Request", html: "<p>Bad request.</p>"))
                continue
            }
            guard method == "GET" else {
                connection.sendAll(Self.response(status: "405 Method Not Allowed", html: "<p>Only GET.</p>"))
                continue
            }
            guard let components = URLComponents(string: target), components.path == path else {
                connection.sendAll(Self.response(status: "404 Not Found", html: "<p>Not found.</p>"))
                continue
            }
            connection.sendAll(Self.response(status: "200 OK", html: page))

            // 4. The redirect: the request's target on the redirect URI's origin.
            var redirect = URLComponents(url: redirectURI, resolvingAgainstBaseURL: false)!
            redirect.percentEncodedPath = components.percentEncodedPath
            redirect.percentEncodedQuery = components.percentEncodedQuery
            return redirect.url!
        }
    }

    /// Waits for a `GET` request to the redirect path, responds with `page`, and returns the full requested URL, using
    /// a `Duration` timeout.
    ///
    /// Equivalent to ``waitForRedirect(respondingWith:timeout:)-(_,TimeInterval)``, which is also available on macOS
    /// 12:
    ///
    /// ```swift
    /// let redirect = try await listener.waitForRedirect(respondingWith: page, timeout: .seconds(300))
    /// ```
    ///
    /// - Parameters:
    ///   - page: The HTML body returned to the browser once the redirect arrives.
    ///   - timeout: Maximum time to wait for the redirect.
    /// - Returns: The requested URL combining ``redirectURI``'s scheme, host, and port with the request's path and
    /// query.
    /// - Throws: ``LoopbackRedirectError/timedOut`` on timeout, or `CancellationError` if cancelled.
    @available(macOS 13, *)
    public consuming func waitForRedirect(respondingWith page: String, timeout: Duration) async throws -> URL {
        let (seconds, attoseconds) = timeout.components
        return try await waitForRedirect(
            respondingWith: page,
            timeout: TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
        )
    }

    // MARK: Reading and answering

    /// Monotonic clock in seconds (system uptime) used for deadline calculations.
    private static var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    /// Polling interval, in nanoseconds, between non-blocking socket checks.
    private static let checkInterval: UInt64 = 50_000_000

    /// Maximum request-head size read before giving up on a request.
    private static let maximumHeadLength = 16 * 1024

    /// Reads the HTTP request head (up to the terminating blank line) from `connection`.
    ///
    /// - Parameters:
    ///   - connection: The accepted client socket.
    ///   - deadline: Stop timestamp measured on the same clock as ``now``.
    /// - Returns: The request head, or `nil` if the peer closed or timed out before completing it.
    /// - Throws: `CancellationError` if the task is cancelled.
    private static func readHead(
        of connection: borrowing Socket,
        until deadline: TimeInterval
    ) async throws -> String? {
        var bytes: [UInt8] = []
        while bytes.count < Self.maximumHeadLength {
            do {
                try await Self.wait(until: deadline) { connection.isReadable }
            }
            catch LoopbackRedirectError.timedOut {
                return nil
            }
            guard let received = connection.receive(upTo: 4096), !received.isEmpty else {
                return nil
            }
            bytes += received
            // The head ends with an empty line, CR LF CR LF.
            if let head = String(bytes: bytes, encoding: .utf8), head.contains("\r\n\r\n") {
                return head
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    /// Polls `condition` at short intervals until it evaluates to `true` or `deadline` is reached.
    ///
    /// Sleeping between checks keeps the wait cooperative so the task can be cancelled without blocking Swift threads.
    ///
    /// - Parameters:
    ///   - deadline: Stop timestamp measured on the same clock as ``now``.
    ///   - condition: The readiness predicate to poll.
    /// - Throws: ``LoopbackRedirectError/timedOut`` once `deadline` passes, or `CancellationError` if cancelled.
    private static func wait(until deadline: TimeInterval, for condition: () -> Bool) async throws {
        while !condition() {
            guard now < deadline else {
                throw LoopbackRedirectError.timedOut
            }
            try await Task.sleep(nanoseconds: checkInterval)
        }
    }

    /// Parses the HTTP method and request target from the first line of a request head (such as `GET /?code=…
    /// HTTP/1.1`).
    ///
    /// - Returns: The method and target, or `nil` if the first line is not a valid request line.
    static func requestLine(of head: String) -> (method: String, target: String)? {
        guard let line = head.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return nil
        }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."), parts[1].hasPrefix("/") else {
            return nil
        }
        return (String(parts[0]), String(parts[1]))
    }

    /// Builds a complete HTTP response carrying an HTML body and closing the connection.
    static func response(status: String, html: String) -> [UInt8] {
        let body = Array(html.utf8)
        let head = [
            "HTTP/1.1 \(status)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        return Array(head.utf8) + body
    }
}

// MARK: - LoopbackRedirectError

/// An error thrown by ``LoopbackRedirectListener``.
public enum LoopbackRedirectError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Creating or binding the listening socket failed at the named system call (for example, `bind`).
    case socketFailed(String)
    /// The redirect did not arrive before the timeout elapsed.
    case timedOut

    /// A human-readable description of the error.
    public var description: String {
        switch self {
        case let .socketFailed(function):
            "the loopback socket could not be created: \(function) failed"
        case .timedOut:
            "the redirect did not arrive in time"
        }
    }
}
