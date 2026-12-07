import CGTK

// MARK: - GObject pointers

/// The same GObject, seen as an instance of another class of its hierarchy, as C's casts such as `GTK_WIDGET()` see it.
///
/// - Parameters:
///   - pointer: A pointer to the object.
///   - type: The class to see it as; usually inferred from where the result goes.
/// - Returns: The pointer, typed as the class.
func gObject<Class>(
    _ pointer: UnsafeMutableRawPointer,
    as type: Class.Type = Class.self
) -> UnsafeMutablePointer<Class> {
    pointer.assumingMemoryBound(to: Class.self)
}

/// The same GObject, seen as an instance of an interface or of a class whose structure GTK keeps private, such as
/// `GtkNative` or `GdkSurface`, which Swift sees as opaque pointers.
func gOpaque(_ pointer: UnsafeMutableRawPointer) -> OpaquePointer {
    .init(pointer)
}

// MARK: - GError

/// Frees a GError, and returns its message, or `nil` if there's no error.
func takeMessage(of error: UnsafeMutablePointer<GError>?) -> String? {
    guard let error else {
        return nil
    }
    defer { g_error_free(error) }
    return error.pointee.message.map { String(cString: $0) } ?? "unknown error"
}

// MARK: - SignalReceiver

/// What the handlers of GObject signals receive as their data: a weak reference to the Swift object that handles the
/// signals.
///
/// Signal handlers are functions of their files, which find their object with ``object(from:as:)``. GTK emits its
/// signals on its thread, where the receiver, like the objects that use it, is used only. Each connection holds the
/// receiver until it's disconnected, so a handler never sees a receiver that was released, and the object can go before
/// its connections.
final class SignalReceiver: @unchecked Sendable {
    /// The object that handles the signals.
    private weak var object: AnyObject?

    /// Creates a receiver for the signals of `object`.
    init(_ object: AnyObject) {
        self.object = object
    }

    /// The data that the handlers receive.
    private var data: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }

    /// Connects a handler to a signal of a GObject.
    ///
    /// - Parameters:
    ///   - instance: The object that emits the signal.
    ///   - signal: The signal's name, with its detail if it has one, such as `notify::maximized`.
    ///   - handler: A `@convention(c)` function whose parameters are the signal's, followed by the receiver's data.
    func connect<Handler>(_ instance: UnsafeMutableRawPointer, _ signal: String, _ handler: Handler) {
        precondition(MemoryLayout<Handler>.size == MemoryLayout<GCallback>.size, "SwiftDuet: not a C function")
        let callback = unsafeBitCast(handler, to: GCallback.self)
        let data = Unmanaged.passRetained(self).toOpaque()
        g_signal_connect_data(instance, signal, callback, data, releaseReceiver, GConnectFlags(rawValue: 0))
    }

    /// The data to give a registration whose callbacks receive it, such as a D-Bus object's, with
    /// ``releaseSignalReceiver(_:)`` as the function that frees it: the receiver, retained until GLib frees it.
    func retainedData() -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Disconnects every handler of this receiver from a GObject.
    func disconnect(from instance: UnsafeMutableRawPointer) {
        g_signal_handlers_disconnect_matched(instance, CGTKSignalMatchData, 0, 0, nil, nil, data)
    }

    /// The object of the receiver whose data a handler received, if it's still there and of the given class.
    static func object<Object: AnyObject>(from data: UnsafeMutableRawPointer?, as type: Object.Type) -> Object? {
        guard let data else {
            return nil
        }
        return Unmanaged<SignalReceiver>.fromOpaque(data).takeUnretainedValue().object as? Object
    }
}

/// Releases the receiver that a connection held, when GLib disconnects it.
private func releaseReceiver(_ data: UnsafeMutableRawPointer?, _ closure: UnsafeMutablePointer<GClosure>?) {
    if let data {
        Unmanaged<SignalReceiver>.fromOpaque(data).release()
    }
}

/// The `GDestroyNotify` that releases the receiver of ``SignalReceiver/retainedData()``.
func releaseSignalReceiver(_ data: UnsafeMutableRawPointer?) {
    if let data {
        Unmanaged<SignalReceiver>.fromOpaque(data).release()
    }
}

// MARK: - CallbackBox

/// A Swift closure carried through a C function's `user_data`, such as that of a `GAsyncReadyCallback`, and called
/// once, on GTK's thread.
final class CallbackBox<Argument> {
    /// What to call.
    private let body: (Argument) -> Void

    /// Wraps a closure.
    init(_ body: @escaping (Argument) -> Void) {
        self.body = body
    }

    /// The data to give the C function: the box, retained until ``call(_:with:)`` takes it.
    func retainedData() -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Calls the closure of the box whose data a C function gave back, and releases the box.
    static func call(_ data: UnsafeMutableRawPointer?, with argument: Argument) {
        guard let data else {
            return
        }
        Unmanaged<CallbackBox<Argument>>.fromOpaque(data).takeRetainedValue().body(argument)
    }
}
