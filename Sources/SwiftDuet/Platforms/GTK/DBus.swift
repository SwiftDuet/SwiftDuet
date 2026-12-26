import CGTK
import Foundation

// MARK: - DBus

/// Helpers for GLib's D-Bus (`GDBus`) APIs on Linux: accessing the session bus, parsing interface XML, calling methods,
/// emitting signals, and building or reading `GVariant` payloads.
///
/// Although GDBus connections are thread-safe, SwiftDuet registers exported objects on ``GTKThread`` so GLib invokes
/// their method handlers there.
enum DBus {
    /// The bus's own name, which its interface has too.
    static let busName = "org.freedesktop.DBus"
    /// The object path of the bus itself.
    static let busPath = "/org/freedesktop/DBus"
    /// The interface that reads any object's properties, and tells of their changes.
    static let propertiesInterface = "org.freedesktop.DBus.Properties"

    /// Shared process-wide connection to the D-Bus session bus, or `nil` if D-Bus is unavailable.
    ///
    /// GLib only holds a weak reference to the shared connection and frees it when the last caller releases it.
    /// SwiftDuet retains a permanent reference on first access (reporting any connection failure once) so the
    /// connection stays valid for the lifetime of the process.
    static var sessionBus: OpaquePointer? {
        sharedSessionBus.connection
    }

    /// Lazily acquired session bus connection retained for the process lifetime.
    private static let sharedSessionBus = SessionBusConnection()

    /// Parses D-Bus introspection XML and returns the `GDBusInterfaceInfo` for `name` (retained in GLib's node info for
    /// the process lifetime).
    ///
    /// - Parameters:
    ///   - name: D-Bus interface name.
    ///   - xml: Introspection XML containing a `<node>` with that interface.
    /// - Returns: Parsed interface metadata.
    static func interface(_ name: String, in xml: String) -> UnsafeMutablePointer<GDBusInterfaceInfo> {
        var error: UnsafeMutablePointer<GError>?
        guard let node = g_dbus_node_info_new_for_xml(xml, &error),
              let interface = g_dbus_node_info_lookup_interface(node, name) else {
            preconditionFailure("SwiftDuet: the description of \(name) is wrong: \(takeMessage(of: error) ?? "")")
        }
        return interface
    }

    /// Synchronously invokes a D-Bus method on an existing session bus service without auto-starting it.
    ///
    /// - Parameters:
    ///   - connection: D-Bus connection.
    ///   - destination: Target bus name.
    ///   - path: Target object path.
    ///   - interface: Interface defining the method.
    ///   - method: Method name.
    ///   - parameters: Tuple `GVariant` of arguments, or `nil` for none.
    ///   - timeout: Timeout in milliseconds (defaults to 1000 ms).
    /// - Returns: Reply tuple `GVariant` (caller must unref), or `nil` if the call failed.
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

    /// Synchronously invokes a method of the bus itself, such as `NameHasOwner`, as
    /// ``callAndWait(_:destination:path:interface:method:parameters:timeout:)`` does.
    static func callBus(
        _ connection: OpaquePointer,
        _ method: String,
        _ parameters: OpaquePointer?
    ) -> OpaquePointer? {
        callAndWait(
            connection,
            destination: busName,
            path: busPath,
            interface: busName,
            method: method,
            parameters: parameters
        )
    }

    /// Broadcasts a D-Bus signal from an exported object on `connection`.
    ///
    /// - Parameters:
    ///   - connection: D-Bus connection.
    ///   - path: Emitting object path.
    ///   - interface: Signal interface name.
    ///   - signal: Signal name.
    ///   - parameters: Tuple `GVariant` of signal arguments, or `nil` for none.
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

/// Retains GLib's shared session bus connection permanently so it is never torn down while the process is running.
private struct SessionBusConnection: @unchecked Sendable {
    /// Session bus connection, or `nil` if D-Bus is unavailable.
    let connection: OpaquePointer?

    /// Connects to the D-Bus session bus, logging a warning if unavailable.
    init() {
        var error: UnsafeMutablePointer<GError>?
        connection = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, &error)
        if connection == nil, let message = takeMessage(of: error) {
            SDLogger.swiftDuet.warning("The session's D-Bus can't be reached: \(message)")
        }
    }
}

// MARK: - DBusValue

/// Helpers for building and reading `GVariant` values carried over D-Bus.
///
/// Constructor methods return floating references that must be consumed by exactly one parent container or D-Bus call.
enum DBusValue {
    /// Creates a `s` string variant.
    static func string(_ string: String) -> OpaquePointer {
        g_variant_new_string(string)
    }

    /// Creates an `o` object-path variant (must be a valid D-Bus object path).
    static func objectPath(_ path: String) -> OpaquePointer {
        g_variant_new_object_path(path)
    }

    /// Creates an `i` signed 32-bit integer variant.
    static func int32(_ value: Int32) -> OpaquePointer {
        g_variant_new_int32(value)
    }

    /// Creates a `u` unsigned 32-bit integer variant.
    static func uint32(_ value: UInt32) -> OpaquePointer {
        g_variant_new_uint32(value)
    }

    /// Creates a `b` Boolean variant.
    static func bool(_ value: Bool) -> OpaquePointer {
        g_variant_new_boolean(value ? 1 : 0)
    }

    /// Boxes `value` in a `v` variant container.
    static func variant(_ value: OpaquePointer) -> OpaquePointer {
        g_variant_new_variant(value)
    }

    /// Creates an `ay` byte-array variant.
    static func bytes(_ data: Data) -> OpaquePointer {
        // `g_variant_new_fixed_array` rejects a nil base pointer on empty buffers.
        guard !data.isEmpty else {
            return array(of: "y", [])
        }
        return withType("y") { type in
            data.withUnsafeBytes { buffer in
                g_variant_new_fixed_array(type, buffer.baseAddress, gsize(buffer.count), 1)
            }
        }
    }

    /// Creates a tuple `GVariant` from `values`.
    static func tuple(_ values: [OpaquePointer]) -> OpaquePointer {
        let children: [OpaquePointer?] = values
        return children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
    }

    /// Creates a homogeneous `GVariant` array.
    ///
    /// - Parameters:
    ///   - type: Element signature (such as `"s"` or `"{sv}"`), required when `values` is empty.
    ///   - values: Element variants.
    static func array(of type: String, _ values: [OpaquePointer]) -> OpaquePointer {
        let children: [OpaquePointer?] = values
        return withType(type) { type in
            children.withUnsafeBufferPointer { g_variant_new_array(type, $0.baseAddress, gsize($0.count)) }
        }
    }

    /// Creates an `a{sv}` string-to-variant dictionary.
    static func dictionary(_ entries: [(String, OpaquePointer)]) -> OpaquePointer {
        array(of: "{sv}", entries.map { g_variant_new_dict_entry(string($0.0), variant($0.1)) })
    }

    /// Creates an `as` string array.
    static func strings(_ strings: [String]) -> OpaquePointer {
        array(of: "s", strings.map(string))
    }

    /// Creates an `ao` object-path array (each path must be valid).
    static func objectPaths(_ paths: [String]) -> OpaquePointer {
        array(of: "o", paths.map(objectPath))
    }

    /// Creates an `a{ss}` string dictionary sorted by key.
    static func stringDictionary(_ entries: [String: String]) -> OpaquePointer {
        array(
            of: "{ss}",
            entries.sorted { $0.key < $1.key }.map { g_variant_new_dict_entry(string($0.key), string($0.value)) }
        )
    }

    /// Allocates a temporary `GVariantType` for `type`, passes it to `body`, and frees it afterwards.
    private static func withType<Result>(_ type: String, _ body: (OpaquePointer) -> Result) -> Result {
        guard let variantType = g_variant_type_new(type) else {
            preconditionFailure("SwiftDuet: \(type) isn't a GVariant type")
        }
        defer { g_variant_type_free(variantType) }
        return body(variantType)
    }

    // MARK: Reading

    /// Borrows the child `GVariant` at `index`, unreffing it when `body` returns.
    static func child<Result>(of value: OpaquePointer, at index: Int, _ body: (OpaquePointer) -> Result) -> Result {
        let child = g_variant_get_child_value(value, gsize(index))!
        defer { g_variant_unref(child) }
        return body(child)
    }

    /// Returns the number of children in container `value`.
    static func count(of value: OpaquePointer) -> Int {
        Int(g_variant_n_children(value))
    }

    /// Reads the `Int32` child at `index`.
    static func int32(in value: OpaquePointer, at index: Int) -> Int32 {
        child(of: value, at: index) { g_variant_get_int32($0) }
    }

    /// Reads the string or object-path child at `index`.
    static func string(in value: OpaquePointer, at index: Int) -> String {
        child(of: value, at: index) { String(cString: g_variant_get_string($0, nil)) }
    }

    /// Reads the `UInt32` child at `index`.
    static func uint32(in value: OpaquePointer, at index: Int) -> UInt32 {
        child(of: value, at: index) { g_variant_get_uint32($0) }
    }

    /// Reads raw bytes from an `ay` byte-array `GVariant`.
    static func bytes(in value: OpaquePointer) -> Data {
        let size = Int(g_variant_get_size(value))
        guard size > 0, let bytes = g_variant_get_data(value) else {
            return Data()
        }
        return Data(bytes: bytes, count: size)
    }

    /// Reads an `a{ss}` string dictionary into a Swift `[String: String]`.
    static func stringDictionary(in value: OpaquePointer) -> [String: String] {
        var entries: [String: String] = [:]
        for index in 0 ..< count(of: value) {
            child(of: value, at: index) { entry in
                entries[string(in: entry, at: 0)] = string(in: entry, at: 1)
            }
        }
        return entries
    }

    /// Reads the string under `key` of `value`, an `a{sv}` dictionary, or `nil` if there's none, or `value` is of
    /// another type.
    static func string(forKey key: String, in value: OpaquePointer) -> String? {
        guard String(cString: g_variant_get_type_string(value)) == "a{sv}",
              let string = withType("s", { g_variant_lookup_value(value, key, $0) }) else {
            return nil
        }
        defer { g_variant_unref(string) }
        return String(cString: g_variant_get_string(string, nil))
    }

    /// Reads an `as` or `ao` array child at `index`.
    static func strings(in value: OpaquePointer, at index: Int) -> [String] {
        child(of: value, at: index) { array in
            (0 ..< count(of: array)).map { string(in: array, at: $0) }
        }
    }

    /// Reads an `ai` integer array child at `index`.
    static func int32s(in value: OpaquePointer, at index: Int) -> [Int32] {
        child(of: value, at: index) { array in
            (0 ..< count(of: array)).map { int32(in: array, at: $0) }
        }
    }
}
