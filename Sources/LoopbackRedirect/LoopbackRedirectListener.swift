import Foundation

// MARK: - LoopbackRedirectListener

/// A minimal HTTP server on the loopback address that waits for the browser to come back to the application with a
/// redirect, such as an OAuth provider's after the user signs in.
///
/// RFC 8252, *OAuth 2.0 for Native Apps*, asks a desktop application to show the provider's sign-in page in the
/// system's browser, and to receive the answer through a redirect to a port of its own on the loopback address,
/// `http://127.0.0.1:<port>/`. It's the only kind of redirect that Google accepts from a desktop application. The
/// listener does that part, and nothing else: it knows nothing of OAuth, and only gives the application the URL that
/// the browser asked for, whose query holds the provider's answer.
///
/// Create the listener first, so that the system chooses a free port, give the provider its ``redirectURI``, open the
/// sign-in page in the browser, and wait for the redirect:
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
/// A listener receives one redirect. It can't be copied, and waiting uses it up: its socket closes when the wait ends,
/// however it ends, and the compiler refuses a second wait, or a wait in a closure that may outlive the listener's
/// scope, such as a `Task`'s. A task that waits creates the listener itself:
///
/// ```swift
/// waiting = Task {
///     let listener = try LoopbackRedirectListener()
///     redirectURI = listener.redirectURI
///     return try await listener.waitForRedirect(respondingWith: page, timeout: 300)
/// }
/// ```
///
/// A listener that is never waited for closes its socket at the end of its scope.
///
/// The listener accepts connections only from the computer itself, answers each request whose path isn't the redirect
/// URI's, such as the browser's `/favicon.ico`, with `404 Not Found`, and keeps waiting.
public struct LoopbackRedirectListener: ~Copyable, Sendable {
    /// The URL to give the provider as the redirect URI: `http://127.0.0.1:<port><path>`.
    ///
    /// Give the provider exactly this URL, both in the authorization request and in the token request, which must
    /// match.
    public let redirectURI: URL

    /// The path that the redirect comes to.
    private let path: String
    /// The socket that listens on the loopback address, which closes with the listener.
    private let socket: Socket

    /// Creates a listener on the loopback address, 127.0.0.1, at a port that the system chooses among the free ones.
    ///
    /// The socket listens from now on, so the browser can come back as soon as the provider sends it.
    ///
    /// - Parameter path: The path of the redirect URI, which starts with `/`. The default is `/`.
    /// - Throws: ``LoopbackRedirectError/socketFailed(_:)`` if the system refuses the socket.
    public init(path: String = "/") throws(LoopbackRedirectError) {
        let socket = try Socket.listeningOnLoopback()
        let port = try socket.port()
        self.socket = socket
        self.path = path
        redirectURI = URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    /// Waits for the browser to ask for the redirect URI, answers it with a page, and returns the URL it asked for.
    ///
    /// Each connection's first request is read: a `GET` of the redirect URI's path ends the wait; any other request is
    /// answered with an error and the listener keeps waiting. The page is what the user sees in the browser's tab once
    /// the application has the redirect, usually a line that says they can close it.
    ///
    /// The wait ends when the task is cancelled, with `CancellationError`, which is how an application lets the user
    /// give up on a sign-in, or when the time is up.
    ///
    /// The wait uses the listener up: its socket closes when the wait ends, whether with the redirect, with the timeout
    /// or with the cancellation, and the listener can't be used again. The wait runs on the caller's actor, such as the
    /// main actor of a window, and never blocks it: it checks the socket without waiting, and sleeps between checks.
    ///
    /// - Parameters:
    ///   - page: The HTML of the page with which to answer the redirect.
    ///   - timeout: How long to wait for the redirect, in seconds.
    /// - Returns: The URL that the browser asked for, with the redirect URI's scheme, host and port, and the path and
    /// query of the request, such as `http://127.0.0.1:49152/?code=4/0Ab…&state=af0ifjsldkj`.
    /// - Throws: ``LoopbackRedirectError/timedOut`` when the time is up, and `CancellationError` when the task is
    /// cancelled.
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

    /// Waits for the browser to ask for the redirect URI, answers it with a page, and returns the URL it asked for,
    /// with a time limit given as a `Duration`.
    ///
    /// It's ``waitForRedirect(respondingWith:timeout:)-(_,TimeInterval)``, whose time limit is in seconds, and which
    /// macOS 12 has too:
    ///
    /// ```swift
    /// let redirect = try await listener.waitForRedirect(respondingWith: page, timeout: .seconds(300))
    /// ```
    ///
    /// - Parameters:
    ///   - page: The HTML of the page with which to answer the redirect.
    ///   - timeout: How long to wait for the redirect.
    /// - Returns: The URL that the browser asked for, with the redirect URI's scheme, host and port, and the path and
    /// query of the request.
    /// - Throws: ``LoopbackRedirectError/timedOut`` when the time is up, and `CancellationError` when the task is
    /// cancelled.
    @available(macOS 13, *)
    public consuming func waitForRedirect(respondingWith page: String, timeout: Duration) async throws -> URL {
        let (seconds, attoseconds) = timeout.components
        return try await waitForRedirect(
            respondingWith: page,
            timeout: TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
        )
    }

    // MARK: Reading and answering

    /// The time to measure the deadlines with, in seconds since an arbitrary moment: the system's uptime, which only
    /// goes forward.
    private static var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    /// How long to sleep between two checks of the socket.
    private static let checkInterval: UInt64 = 50_000_000

    /// The longest request head that the listener reads, beyond which it stops reading.
    private static let maximumHeadLength = 16 * 1024

    /// Reads a request's head, its lines up to the empty line that ends them, from a connection.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - deadline: When to stop waiting, measured as ``now`` is.
    /// - Returns: The head, or `nil` if the connection closed or failed before sending it all.
    /// - Throws: ``LoopbackRedirectError/timedOut`` if it doesn't arrive before `deadline`, and `CancellationError`.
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

    /// Waits until a condition holds, checking it every few milliseconds.
    ///
    /// The sleep in between lets the task be cancelled, and keeps the waiting off Swift's threads.
    ///
    /// - Parameters:
    ///   - deadline: When to stop, measured as ``now`` is.
    ///   - condition: What to wait for.
    /// - Throws: ``LoopbackRedirectError/timedOut`` at the deadline, and `CancellationError`.
    private static func wait(until deadline: TimeInterval, for condition: () -> Bool) async throws {
        while !condition() {
            guard now < deadline else {
                throw LoopbackRedirectError.timedOut
            }
            try await Task.sleep(nanoseconds: checkInterval)
        }
    }

    /// The method and the target of a request, from its first line, such as `GET /?code=… HTTP/1.1`.
    ///
    /// - Returns: The method and the target, or `nil` if the first line isn't a request line.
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

    /// A whole HTTP response with an HTML page, after which the connection closes.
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

/// An error of a ``LoopbackRedirectListener``.
public enum LoopbackRedirectError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The system refused a step of creating the listening socket, named by the function that failed, such as
    /// `bind`.
    case socketFailed(String)
    /// The redirect didn't arrive in time.
    case timedOut

    /// A description of the error, in English.
    public var description: String {
        switch self {
        case let .socketFailed(function):
            "the loopback socket could not be created: \(function) failed"
        case .timedOut:
            "the redirect did not arrive in time"
        }
    }
}
