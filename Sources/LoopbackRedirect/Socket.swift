#if os(Windows)
    import WinSDK
#elseif canImport(Glibc)
    import Glibc
#else
    import Darwin
#endif

// MARK: - Socket

/// A minimal platform TCP socket wrapper providing only the operations needed by ``LoopbackRedirectListener`` (BSD
/// sockets on macOS and Linux, Winsock on Windows).
///
/// Sockets are non-copyable so ownership remains unique and the underlying handle closes automatically when dropped.
///
/// Every operation except ``sendAll(_:)`` is non-blocking; the listener polls ``isReadable`` between short sleeps so it
/// never blocks Swift's cooperative threads.
struct Socket: ~Copyable, Sendable {
    #if os(Windows)
        /// Native OS socket handle.
        typealias Handle = SOCKET
    #else
        /// Native OS socket handle (file descriptor).
        typealias Handle = Int32
    #endif

    /// Underlying OS socket handle.
    let handle: Handle

    /// Wraps ownership of `handle`, closing it on deinitialisation.
    private init(handle: Handle) {
        self.handle = handle
    }

    /// Closes the socket.
    deinit {
        #if os(Windows)
            closesocket(handle)
        #elseif canImport(Glibc)
            Glibc.close(handle)
        #else
            Darwin.close(handle)
        #endif
    }

    /// Creates a TCP listening socket bound to `127.0.0.1` on an OS-assigned port (retrievable via ``port()``).
    ///
    /// Binding to loopback ensures only connections originating on the local machine can reach the socket.
    ///
    /// - Returns: The bound, listening socket.
    /// - Throws: ``LoopbackRedirectError/socketFailed(_:)`` if any socket setup step fails.
    static func listeningOnLoopback() throws(LoopbackRedirectError) -> Socket {
        #if os(Windows)
            // Winsock needs to be started once in the process before any other call.
            guard isWinsockStarted else {
                throw .socketFailed("WSAStartup")
            }
        #endif

        // 1. A TCP socket for IPv4, which closes by itself if a later step fails.
        let handle = socket(AF_INET, streamType, 0)
        guard handle != invalidHandle else {
            throw .socketFailed("socket")
        }
        let socket = Socket(handle: handle)

        // 2. Bound to 127.0.0.1 and to port 0, which asks the system for any port that is free.
        var address = sockaddr_in()
        #if os(Windows)
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        #else
            #if canImport(Darwin)
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        #endif
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(handle, $0, AddressLength(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            throw .socketFailed("bind")
        }

        // 3. Listening, with room for a few connections that wait to be accepted.
        guard listen(handle, 8) == 0 else {
            throw .socketFailed("listen")
        }
        return socket
    }

    /// Returns the OS-assigned local port to which the socket is bound.
    ///
    /// - Throws: ``LoopbackRedirectError/socketFailed(_:)`` if querying the socket name fails.
    func port() throws(LoopbackRedirectError) -> UInt16 {
        var address = sockaddr_in()
        var length = AddressLength(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(handle, $0, &length) }
        }
        guard named == 0 else {
            throw .socketFailed("getsockname")
        }
        return .init(bigEndian: address.sin_port)
    }

    /// Returns `true` if the socket is immediately readable (either a pending connection or incoming data/EOF).
    var isReadable: Bool {
        #if os(Windows)
            var descriptor = WSAPOLLFD(fd: handle, events: Int16(POLLRDNORM), revents: 0)
            return WSAPoll(&descriptor, 1, 0) > 0
        #else
            var descriptor = pollfd(fd: handle, events: Int16(POLLIN), revents: 0)
            return poll(&descriptor, 1, 0) > 0
        #endif
    }

    /// Accepts a pending client connection reported by ``isReadable``.
    ///
    /// - Returns: The accepted client socket, or `nil` if accepting failed.
    func acceptConnection() -> Socket? {
        let connection = accept(handle, nil, nil)
        guard connection != invalidHandle else {
            return nil
        }
        #if canImport(Darwin)
            // Writing to a connection that the other side closed must fail, not stop the process with SIGPIPE.
            var yes: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return Socket(handle: connection)
    }

    /// Reads up to `count` available bytes without blocking.
    ///
    /// - Returns: The received bytes (empty on graceful EOF), or `nil` on error.
    func receive(upTo count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        let received = bytes.withUnsafeMutableBytes { buffer in
            #if os(Windows)
                Int(recv(handle, buffer.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(count), 0))
            #else
                recv(handle, buffer.baseAddress, count, 0)
            #endif
        }
        guard received >= 0 else {
            return nil
        }
        return Array(bytes.prefix(received))
    }

    /// Sends all bytes, stopping early if the peer closes the connection or writing fails.
    func sendAll(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            let sent = bytes[offset...].withUnsafeBytes { buffer in
                #if os(Windows)
                    Int(send(handle, buffer.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(buffer.count), 0))
                #elseif canImport(Glibc)
                    // MSG_NOSIGNAL: a connection that the other side closed fails, not stops the process with SIGPIPE.
                    send(handle, buffer.baseAddress, buffer.count, Int32(MSG_NOSIGNAL))
                #else
                    send(handle, buffer.baseAddress, buffer.count, 0)
                #endif
            }
            guard sent > 0 else {
                return
            }
            offset += sent
        }
    }
}

// MARK: - Platform constants

#if os(Windows)
    /// Sentinel handle returned by `socket` and `accept` on failure.
    private let invalidHandle = INVALID_SOCKET
    /// Socket type constant for TCP streams.
    private let streamType = SOCK_STREAM
    /// Type representing a socket address length.
    private typealias AddressLength = Int32

    /// Initialises Winsock 2.2 once on first access and returns whether startup succeeded.
    private let isWinsockStarted: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()
#else
    /// Sentinel descriptor returned by `socket` and `accept` on failure.
    private let invalidHandle: Int32 = -1
    #if canImport(Glibc)
        /// Socket type constant for TCP streams (`SOCK_STREAM` is an enum in Glibc).
        private let streamType = Int32(SOCK_STREAM.rawValue)
    #else
        /// Socket type constant for TCP streams.
        private let streamType = SOCK_STREAM
    #endif
    /// Type representing a socket address length.
    private typealias AddressLength = socklen_t
#endif
