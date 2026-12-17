import CGTK

// MARK: - GObject pointers

/// Reinterprets a raw GObject pointer as a typed `UnsafeMutablePointer<Class>` (equivalent to C casts such as
/// `GTK_WIDGET()`).
///
/// - Parameters:
///   - pointer: Raw pointer to the GObject.
///   - type: Target C struct type (typically inferred from context).
/// - Returns: Typed pointer to `Class`.
func gObject<Class>(
    _ pointer: UnsafeMutableRawPointer,
    as type: Class.Type = Class.self
) -> UnsafeMutablePointer<Class> {
    pointer.assumingMemoryBound(to: Class.self)
}

/// Converts a raw GObject pointer to an `OpaquePointer` for private or interface types (such as `GtkNative` or
/// `GdkSurface`).
func gOpaque(_ pointer: UnsafeMutableRawPointer) -> OpaquePointer {
    .init(pointer)
}

// MARK: - GError

/// Extracts the message from `error` and frees the `GError`, returning `nil` if `error` is `nil`.
func takeMessage(of error: UnsafeMutablePointer<GError>?) -> String? {
    guard let error else {
        return nil
    }
    defer { g_error_free(error) }
    return error.pointee.message.map { String(cString: $0) } ?? "unknown error"
}

// MARK: - SignalReceiver

/// Holds a weak reference to a Swift object for use as `user_data` in GObject signal handlers and D-Bus callbacks.
///
/// Signal handlers are file-level `@convention(c)` functions that unwrap their target via ``object(from:as:)``. Each
/// signal connection retains this `SignalReceiver` until disconnected, preventing dangling `user_data` pointers even if
/// the target Swift object is deallocated beforehand. Used exclusively on ``GTKThread``.
final class SignalReceiver: @unchecked Sendable {
    /// Weak reference to the target Swift object.
    private weak var object: AnyObject?

    /// Creates a signal receiver targeting `object`.
    init(_ object: AnyObject) {
        self.object = object
    }

    /// Unretained pointer passed to `g_signal_handlers_disconnect_matched`.
    private var data: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }

    /// Connects a C signal callback to `instance`.
    ///
    /// - Parameters:
    ///   - instance: GObject emitting the signal.
    ///   - signal: Signal name (optionally with detail, such as `notify::maximized`).
    ///   - handler: `@convention(c)` callback matching the signal signature with `user_data` last.
    func connect<Handler>(_ instance: UnsafeMutableRawPointer, _ signal: String, _ handler: Handler) {
        precondition(MemoryLayout<Handler>.size == MemoryLayout<GCallback>.size, "SwiftDuet: not a C function")
        let callback = unsafeBitCast(handler, to: GCallback.self)
        let data = Unmanaged.passRetained(self).toOpaque()
        g_signal_connect_data(instance, signal, callback, data, releaseReceiver, GConnectFlags(rawValue: 0))
    }

    /// Returns a retained pointer for APIs that take a `GDestroyNotify` cleanup callback (pass
    /// ``releaseSignalReceiver(_:)``).
    func retainedData() -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Disconnects all signal handlers associated with this receiver from `instance`.
    func disconnect(from instance: UnsafeMutableRawPointer) {
        g_signal_handlers_disconnect_matched(instance, CGTKSignalMatchData, 0, 0, nil, nil, data)
    }

    /// Unwraps the target object from `data` if it is still alive and of `type`.
    static func object<Object: AnyObject>(from data: UnsafeMutableRawPointer?, as type: Object.Type) -> Object? {
        guard let data else {
            return nil
        }
        return Unmanaged<SignalReceiver>.fromOpaque(data).takeUnretainedValue().object as? Object
    }
}

/// `GClosureNotify` releasing a `SignalReceiver` when a signal connection is disconnected.
private func releaseReceiver(_ data: UnsafeMutableRawPointer?, _ closure: UnsafeMutablePointer<GClosure>?) {
    if let data {
        Unmanaged<SignalReceiver>.fromOpaque(data).release()
    }
}

/// `GDestroyNotify` releasing a pointer returned by ``SignalReceiver/retainedData()``.
func releaseSignalReceiver(_ data: UnsafeMutableRawPointer?) {
    if let data {
        Unmanaged<SignalReceiver>.fromOpaque(data).release()
    }
}

// MARK: - CallbackBox

/// One-shot Swift closure wrapper passed as `user_data` to GLib `GAsyncReadyCallback` functions on GTK's thread.
final class CallbackBox<Argument> {
    /// Closure invoked once on completion.
    private let body: (Argument) -> Void

    /// Wraps `body`.
    init(_ body: @escaping (Argument) -> Void) {
        self.body = body
    }

    /// Returns a retained pointer consumed once by ``call(_:with:)``.
    func retainedData() -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Consumes the retained ``CallbackBox`` from `data` and invokes it with `argument`.
    static func call(_ data: UnsafeMutableRawPointer?, with argument: Argument) {
        guard let data else {
            return
        }
        Unmanaged<CallbackBox<Argument>>.fromOpaque(data).takeRetainedValue().body(argument)
    }
}
