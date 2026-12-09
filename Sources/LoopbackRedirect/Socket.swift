#if os(Windows)
    import WinSDK
#elseif canImport(Glibc)
    import Glibc
#else
    import Darwin
#endif

// MARK: - Socket

/// A TCP socket of the system's, with only the calls that ``LoopbackRedirectListener`` needs: BSD sockets on macOS and
/// Linux, Winsock on Windows.
///
/// A socket can't be copied, so it has a single owner, and it closes when that owner is done with it: at the end of the
/// scope of a local, or with the listener that holds it.
///
/// Every call but ``sendAll(_:)`` returns at once: the listener waits by asking ``isReadable`` again after a short
/// sleep, so it never blocks a thread of Swift's concurrency.
struct Socket: ~Copyable, Sendable {
    #if os(Windows)
        /// The system's handle of a socket.
        typealias Handle = SOCKET
    #else
        /// The system's handle of a socket: a file descriptor.
        typealias Handle = Int32
    #endif

    /// The system's handle of the socket.
    let handle: Handle

    /// Takes ownership of a handle, which the socket closes.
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

    /// Creates a TCP socket that listens on the loopback address, 127.0.0.1, at a port that the system chooses, which
    /// ``port()`` gives.
    ///
    /// Only the computer itself can connect to the loopback address, so nothing else on the network can reach the
    /// socket.
    ///
    /// - Returns: The socket.
    /// - Throws: ``LoopbackRedirectError/socketFailed(_:)`` if a step fails.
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

    /// The port that the socket is bound to, which the system chose.
    ///
    /// - Throws: ``LoopbackRedirectError/socketFailed(_:)`` if the system doesn't say.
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

    /// Whether the socket has something to read now: a connection to accept, for a listening socket, or bytes or the
    /// end of the stream, for a connection.
    var isReadable: Bool {
        #if os(Windows)
            var descriptor = WSAPOLLFD(fd: handle, events: Int16(POLLRDNORM), revents: 0)
            return WSAPoll(&descriptor, 1, 0) > 0
        #else
            var descriptor = pollfd(fd: handle, events: Int16(POLLIN), revents: 0)
            return poll(&descriptor, 1, 0) > 0
        #endif
    }

    /// Accepts a connection that is waiting, which ``isReadable`` announced.
    ///
    /// - Returns: The connection's socket, or `nil` if it could not be accepted.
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

    /// Reads the bytes that have arrived, up to `count`.
    ///
    /// - Returns: The bytes, empty when the other side closed the connection, or `nil` after an error.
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

    /// Writes all the bytes, or as many as the connection takes before it fails.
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
    /// The handle that `socket` and `accept` return when they fail.
    private let invalidHandle = INVALID_SOCKET
    /// The type of a TCP socket.
    private let streamType = SOCK_STREAM
    /// The type of the length of a socket address.
    private typealias AddressLength = Int32

    /// Whether Winsock, version 2.2, started, which it does the first time this is read.
    private let isWinsockStarted: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()
#else
    /// The handle that `socket` and `accept` return when they fail.
    private let invalidHandle: Int32 = -1
    #if canImport(Glibc)
        /// The type of a TCP socket, an enumeration in Glibc.
        private let streamType = Int32(SOCK_STREAM.rawValue)
    #else
        /// The type of a TCP socket.
        private let streamType = SOCK_STREAM
    #endif
    /// The type of the length of a socket address.
    private typealias AddressLength = socklen_t
#endif
