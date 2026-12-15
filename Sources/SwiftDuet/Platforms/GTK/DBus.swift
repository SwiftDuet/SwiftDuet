import CGTK
import Foundation

// MARK: - DBus

/// What SwiftDuet's Linux port needs of GDBus, GLib's D-Bus, which comes with GTK: the session bus, the interfaces that
/// its objects export, and the GVariant values that its messages carry.
///
/// GDBus can be used from any thread, but the objects that SwiftDuet exports are registered on ``GTKThread``, so that
/// GLib calls their methods there, where the objects are used only.
enum DBus {
    /// The connection to the session bus that GLib shares in the process, or `nil` if there's none, as in a session
    /// without D-Bus.
    ///
    /// GLib holds the shared connection only weakly: once nothing in the process holds a reference to it, it closes and
    /// is freed, and a caller that kept it would use freed memory. So SwiftDuet takes a reference of its own the first
    /// time the connection is needed, on any thread, and keeps it for the whole process; a session without D-Bus is
    /// reported then, once.
    static var sessionBus: OpaquePointer? {
        sharedSessionBus.connection
    }

    /// The connection to the session bus, with SwiftDuet's reference, taken the first time it's needed.
    private static let sharedSessionBus = SessionBusConnection()

    /// The description of an interface, read from D-Bus's introspection XML, which GLib keeps for the whole process.
    ///
    /// - Parameters:
    ///   - xml: A `<node>` that has the interface.
    ///   - name: The interface's name.
    /// - Returns: The interface's description.
    static func interface(_ name: String, in xml: String) -> UnsafeMutablePointer<GDBusInterfaceInfo> {
        var error: UnsafeMutablePointer<GError>?
        guard let node = g_dbus_node_info_new_for_xml(xml, &error),
              let interface = g_dbus_node_info_lookup_interface(node, name) else {
            preconditionFailure("SwiftDuet: the description of \(name) is wrong: \(takeMessage(of: error) ?? "")")
        }
        return interface
    }

    /// Calls a method of another program on the session bus, and waits for its answer, for a second at most unless
    /// `timeout` says otherwise, without starting the program if it isn't running.
    ///
    /// - Parameters:
    ///   - connection: The connection to the bus.
    ///   - destination: The bus name of the program.
    ///   - path: The object's path.
    ///   - interface: The method's interface.
    ///   - method: The method's name.
    ///   - parameters: The parameters, a tuple, or `nil` for none.
    ///   - timeout: How long to wait for the answer, in milliseconds.
    /// - Returns: The answer, a tuple, with a reference that the caller releases, or `nil` if the call failed.
    static func callAndWait(
        _ connection: OpaquePointer,
        destination: String,
        path: String,
        interface: String,
        method: String,
        parameters: OpaquePointer?,
        timeout: Int32 = 1000
    ) -> OpaquePointer? {
        var error: UnsafeMutablePointer<GError>?
        let answer = g_dbus_connection_call_sync(
            connection,
            destination,
            path,
            interface,
            method,
            parameters,
            nil,
            CGTKDBusCallNoAutoStart,
            timeout,
            nil,
            &error
        )
        _ = takeMessage(of: error)
        return answer
    }

    /// Emits a signal of one of the process's objects, to every program that listens.
    ///
    /// - Parameters:
    ///   - connection: The connection to the bus.
    ///   - path: The object's path.
    ///   - interface: The signal's interface.
    ///   - signal: The signal's name.
    ///   - parameters: The parameters, a tuple, or `nil` for none.
    static func emit(
        _ connection: OpaquePointer,
        path: String,
        interface: String,
        signal: String,
        parameters: OpaquePointer? = nil
    ) {
        var error: UnsafeMutablePointer<GError>?
        if g_dbus_connection_emit_signal(connection, nil, path, interface, signal, parameters, &error) == 0 {
            SDLogger.swiftDuet.warning(
                "The D-Bus signal \(interface).\(signal) couldn't be emitted: \(takeMessage(of: error) ?? "")"
            )
        }
    }
}

// MARK: - SessionBusConnection

/// The connection to the session bus that GLib shares in the process, with a reference that is never released, so that
/// the connection lives as long as the process. GDBus's connections can be used from any thread.
private struct SessionBusConnection: @unchecked Sendable {
    /// The connection, or `nil` if there's no session bus.
    let connection: OpaquePointer?

    /// Connects to the session bus, or reports why it can't.
    init() {
        var error: UnsafeMutablePointer<GError>?
        connection = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, &error)
        if connection == nil, let message = takeMessage(of: error) {
            SDLogger.swiftDuet.warning("The session's D-Bus can't be reached: \(message)")
        }
    }
}

// MARK: - DBusValue

/// Makes and reads the GVariant values that D-Bus's messages carry.
///
/// The values made are floating references, which the container or the call that receives them takes; each must be
/// given to exactly one.
enum DBusValue {
    /// A string.
    static func string(_ string: String) -> OpaquePointer {
        g_variant_new_string(string)
    }

    /// An object's path, which must be valid.
    static func objectPath(_ path: String) -> OpaquePointer {
        g_variant_new_object_path(path)
    }

    /// A signed 32-bit integer.
    static func int32(_ value: Int32) -> OpaquePointer {
        g_variant_new_int32(value)
    }

    /// An unsigned 32-bit integer.
    static func uint32(_ value: UInt32) -> OpaquePointer {
        g_variant_new_uint32(value)
    }

    /// A Boolean value.
    static func bool(_ value: Bool) -> OpaquePointer {
        g_variant_new_boolean(value ? 1 : 0)
    }

    /// A value of any type, inside a variant.
    static func variant(_ value: OpaquePointer) -> OpaquePointer {
        g_variant_new_variant(value)
    }

    /// A bytes array, `ay`.
    static func bytes(_ data: Data) -> OpaquePointer {
        // Empty bytes may have no address, which `g_variant_new_fixed_array` doesn't take.
        guard !data.isEmpty else {
            return array(of: "y", [])
        }
        return withType("y") { type in
            data.withUnsafeBytes { buffer in
                g_variant_new_fixed_array(type, buffer.baseAddress, gsize(buffer.count), 1)
            }
        }
    }

    /// A tuple of values, in order.
    static func tuple(_ values: [OpaquePointer]) -> OpaquePointer {
        let children: [OpaquePointer?] = values
        return children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
    }

    /// An array of values of the same type.
    ///
    /// - Parameters:
    ///   - type: The elements' type, such as `"s"` or `"{sv}"`, which an empty array needs.
    ///   - values: The elements.
    static func array(of type: String, _ values: [OpaquePointer]) -> OpaquePointer {
        let children: [OpaquePointer?] = values
        return withType(type) { type in
            children.withUnsafeBufferPointer { g_variant_new_array(type, $0.baseAddress, gsize($0.count)) }
        }
    }

    /// A dictionary of strings and variants, `a{sv}`.
    static func dictionary(_ entries: [(String, OpaquePointer)]) -> OpaquePointer {
        array(of: "{sv}", entries.map { g_variant_new_dict_entry(string($0.0), variant($0.1)) })
    }

    /// An array of strings, `as`.
    static func strings(_ strings: [String]) -> OpaquePointer {
        array(of: "s", strings.map(string))
    }

    /// An array of object paths, `ao`, each of which must be valid.
    static func objectPaths(_ paths: [String]) -> OpaquePointer {
        array(of: "o", paths.map(objectPath))
    }

    /// A dictionary of strings, `a{ss}`, in the order of its keys.
    static func stringDictionary(_ entries: [String: String]) -> OpaquePointer {
        array(
            of: "{ss}",
            entries.sorted { $0.key < $1.key }.map { g_variant_new_dict_entry(string($0.key), string($0.value)) }
        )
    }

    /// Calls `body` with a GVariant type made from its string, which lives until `body` returns.
    private static func withType<Result>(_ type: String, _ body: (OpaquePointer) -> Result) -> Result {
        guard let variantType = g_variant_type_new(type) else {
            preconditionFailure("SwiftDuet: \(type) isn't a GVariant type")
        }
        defer { g_variant_type_free(variantType) }
        return body(variantType)
    }

    // MARK: Reading

    /// The child of a container at `index`, with a reference that `body` doesn't keep.
    static func child<Result>(of value: OpaquePointer, at index: Int, _ body: (OpaquePointer) -> Result) -> Result {
        let child = g_variant_get_child_value(value, gsize(index))!
        defer { g_variant_unref(child) }
        return body(child)
    }

    /// The number of children of a container.
    static func count(of value: OpaquePointer) -> Int {
        Int(g_variant_n_children(value))
    }

    /// The signed 32-bit integer that a container has at `index`.
    static func int32(in value: OpaquePointer, at index: Int) -> Int32 {
        child(of: value, at: index) { g_variant_get_int32($0) }
    }

    /// The string or object path that a container has at `index`.
    static func string(in value: OpaquePointer, at index: Int) -> String {
        child(of: value, at: index) { String(cString: g_variant_get_string($0, nil)) }
    }

    /// The unsigned 32-bit integer that a container has at `index`.
    static func uint32(in value: OpaquePointer, at index: Int) -> UInt32 {
        child(of: value, at: index) { g_variant_get_uint32($0) }
    }

    /// The bytes of an array of bytes, `ay`.
    static func bytes(in value: OpaquePointer) -> Data {
        let size = Int(g_variant_get_size(value))
        guard size > 0, let bytes = g_variant_get_data(value) else {
            return Data()
        }
        return Data(bytes: bytes, count: size)
    }

    /// The entries of a dictionary of strings, `a{ss}`.
    static func stringDictionary(in value: OpaquePointer) -> [String: String] {
        var entries: [String: String] = [:]
        for index in 0 ..< count(of: value) {
            child(of: value, at: index) { entry in
                entries[string(in: entry, at: 0)] = string(in: entry, at: 1)
            }
        }
        return entries
    }

    /// The strings or object paths of the array that a container has at `index`.
    static func strings(in value: OpaquePointer, at index: Int) -> [String] {
        child(of: value, at: index) { array in
            (0 ..< count(of: array)).map { string(in: array, at: $0) }
        }
    }

    /// The signed 32-bit integers of the array that a container has at `index`.
    static func int32s(in value: OpaquePointer, at index: Int) -> [Int32] {
        child(of: value, at: index) { array in
            (0 ..< count(of: array)).map { int32(in: array, at: $0) }
        }
    }
}
