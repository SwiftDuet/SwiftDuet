@testable import LoopbackRedirect
import Foundation
import Testing

#if os(Windows)
    import WinSDK
#elseif canImport(Glibc)
    import Glibc
#else
    import Darwin
#endif

// MARK: - Redirect

/// What the listener waits for, how it answers, and when it gives up.
struct LoopbackRedirectTests {
    /// The redirect URI is on 127.0.0.1, at the port that the system chose, with the path.
    @Test func redirectURI() throws {
        let listener = try LoopbackRedirectListener(path: "/callback")
        let uri = listener.redirectURI
        #expect(uri.scheme == "http")
        #expect(uri.host() == "127.0.0.1")
        #expect((uri.port ?? 0) > 0)
        #expect(uri.path() == "/callback")
    }

    /// Two listeners get different ports.
    @Test func portsDiffer() throws {
        let first = try LoopbackRedirectListener()
        let second = try LoopbackRedirectListener()
        #expect(first.redirectURI.port != second.redirectURI.port)
    }

    /// A GET of the path ends the wait with the URL asked for, and the browser gets the page, with a time limit given
    /// as a `Duration`.
    @Test func redirect() async throws {
        let listener = try LoopbackRedirectListener()
        let port = try #require(listener.redirectURI.port)
        let browser = browsing { request(port: port, "GET /?code=4%2F0Ab&state=xyz HTTP/1.1\r\nHost: x\r\n\r\n") }

        let redirect = try await listener.waitForRedirect(respondingWith: "<p>Done.</p>", timeout: .seconds(10))
        #expect(redirect.absoluteString == "http://127.0.0.1:\(port)/?code=4%2F0Ab&state=xyz")
        let components = try #require(URLComponents(url: redirect, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "code" }?.value == "4/0Ab")

        let response = await browser.value
        #expect(response.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(response.hasSuffix("\r\n\r\n<p>Done.</p>"))
    }

    /// A request of another path, such as the browser's favicon, gets 404, and the listener keeps waiting.
    @Test func otherPath() async throws {
        let listener = try LoopbackRedirectListener(path: "/callback")
        let port = try #require(listener.redirectURI.port)
        let browser = browsing {
            let favicon = request(port: port, "GET /favicon.ico HTTP/1.1\r\n\r\n")
            let callback = request(port: port, "GET /callback?code=c HTTP/1.1\r\n\r\n")
            return (favicon, callback)
        }

        let redirect = try await listener.waitForRedirect(respondingWith: "ok", timeout: 10)
        #expect(redirect.query() == "code=c")
        let (favicon, callback) = await browser.value
        #expect(favicon.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(callback.hasPrefix("HTTP/1.1 200 OK\r\n"))
    }

    /// A method other than GET gets 405, and the listener keeps waiting.
    @Test func otherMethod() async throws {
        let listener = try LoopbackRedirectListener()
        let port = try #require(listener.redirectURI.port)
        let browser = browsing {
            let post = request(port: port, "POST /?code=p HTTP/1.1\r\nContent-Length: 0\r\n\r\n")
            _ = request(port: port, "GET /?code=g HTTP/1.1\r\n\r\n")
            return post
        }

        let redirect = try await listener.waitForRedirect(respondingWith: "ok", timeout: 10)
        #expect(redirect.query() == "code=g")
        #expect(await browser.value.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"))
    }

    /// The shortest time, in seconds, that a wait with a timeout of 0.2 seconds may take.
    ///
    /// On Windows, the system uptime that the listener measures the timeout with advances only every 10 to 16
    /// milliseconds, so the wait can end up to that much earlier by the clock of the tests.
    private static let shortestWait: TimeInterval = 0.18

    /// Without a redirect, the wait ends at the timeout, given in seconds.
    @Test func timeout() async throws {
        let start = Date()
        await #expect(throws: LoopbackRedirectError.timedOut) {
            let listener = try LoopbackRedirectListener()
            return try await listener.waitForRedirect(respondingWith: "ok", timeout: 0.2)
        }
        #expect(Date().timeIntervalSince(start) >= Self.shortestWait)
    }

    /// Without a redirect, the wait ends at the timeout, given as a `Duration`.
    @Test func timeoutAsDuration() async throws {
        let start = Date()
        await #expect(throws: LoopbackRedirectError.timedOut) {
            let listener = try LoopbackRedirectListener()
            return try await listener.waitForRedirect(respondingWith: "ok", timeout: .milliseconds(200))
        }
        #expect(Date().timeIntervalSince(start) >= Self.shortestWait)
    }

    /// Cancelling the task ends the wait with `CancellationError`.
    @Test func cancellation() async throws {
        let waiting = Task {
            let listener = try LoopbackRedirectListener()
            return try await listener.waitForRedirect(respondingWith: "ok", timeout: 60)
        }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        await #expect(throws: CancellationError.self) {
            try await waiting.value
        }
    }

    /// The wait uses the listener up: once it has the redirect, the socket is closed, and the port refuses the browser.
    @Test func closesAfterRedirect() async throws {
        let listener = try LoopbackRedirectListener()
        let port = try #require(listener.redirectURI.port)
        let browser = browsing { request(port: port, "GET / HTTP/1.1\r\n\r\n") }

        _ = try await listener.waitForRedirect(respondingWith: "ok", timeout: 10)
        #expect(await browser.value.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(await browsing { request(port: port, "GET / HTTP/1.1\r\n\r\n") }.value.isEmpty)
    }

    /// The socket is closed when the wait ends at the timeout, too.
    @Test func closesAfterTimeout() async throws {
        let listener = try LoopbackRedirectListener()
        let port = try #require(listener.redirectURI.port)
        // The listener can't be used up inside #expect's closure, which only borrows what it captures.
        do {
            let redirect = try await listener.waitForRedirect(respondingWith: "ok", timeout: 0.1)
            Issue.record("The wait returned \(redirect)")
        }
        catch {
            #expect(error as? LoopbackRedirectError == .timedOut)
        }
        #expect(await browsing { request(port: port, "GET / HTTP/1.1\r\n\r\n") }.value.isEmpty)
    }

    /// A listener that is never waited for closes its socket at the end of its scope.
    @Test func closesAtEndOfScope() async throws {
        let port: Int
        do {
            let listener = try LoopbackRedirectListener()
            port = try #require(listener.redirectURI.port)
        }
        #expect(await browsing { request(port: port, "GET / HTTP/1.1\r\n\r\n") }.value.isEmpty)
    }

    /// The request line gives the method and the target, and nothing for what isn't one.
    @Test func requestLine() {
        let line = LoopbackRedirectListener.requestLine(of: "GET /?a=1 HTTP/1.1\r\nHost: x\r\n\r\n")
        #expect(line?.method == "GET")
        #expect(line?.target == "/?a=1")
        #expect(LoopbackRedirectListener.requestLine(of: "GET /\r\n\r\n") == nil)
        #expect(LoopbackRedirectListener.requestLine(of: "GET http://x/ HTTP/1.1\r\n\r\n") == nil)
        #expect(LoopbackRedirectListener.requestLine(of: "") == nil)
    }
}

// MARK: - A browser

/// Runs a blocking function, such as ``request(port:_:)``, on a thread of its own, and gives a task that finishes with
/// its result.
///
/// The tests run in parallel, and a blocking call in a task would take one of the few threads of Swift's concurrency
/// pool, which has as many as the computer has cores. With enough of them blocked, the listener's wait, which would end
/// their connections, would have no thread to run on, and every test would wait for another.
private func browsing<Result: Sendable>(_ body: @escaping @Sendable () -> Result) -> Task<Result, Never> {
    Task {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: body()) }
        }
    }
}

/// Sends a request to 127.0.0.1 at a port, as a browser would, and returns the whole response, read until the server
/// closes the connection. It blocks, so tests call it in a detached task.
private func request(port: Int, _ text: String) -> String {
    #if os(Windows)
        var data = WSADATA()
        _ = WSAStartup(0x0202, &data)
        let handle = socket(AF_INET, SOCK_STREAM, 0)
    #elseif canImport(Glibc)
        let handle = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
        let handle = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    defer {
        #if os(Windows)
            closesocket(handle)
        #else
            close(handle)
        #endif
    }

    var address = sockaddr_in()
    #if os(Windows)
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
    #else
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    #endif
    address.sin_port = UInt16(port).bigEndian
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            #if os(Windows)
                connect(handle, $0, Int32(MemoryLayout<sockaddr_in>.size))
            #else
                connect(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            #endif
        }
    }
    guard connected == 0 else {
        return ""
    }

    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { buffer in
        #if os(Windows)
            send(handle, buffer.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(buffer.count), 0)
        #else
            send(handle, buffer.baseAddress, buffer.count, 0)
        #endif
    }

    var response: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let received = buffer.withUnsafeMutableBytes { raw in
            #if os(Windows)
                Int(recv(handle, raw.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(raw.count), 0))
            #else
                recv(handle, raw.baseAddress, raw.count, 0)
            #endif
        }
        guard received > 0 else {
            break
        }
        response += buffer.prefix(received)
    }
    return .init(decoding: response, as: UTF8.self)
}
