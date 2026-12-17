import CGTK
import Foundation

// MARK: - GTKInstanceChannel

/// Coordinates single-instance discovery on Linux via the D-Bus session bus (supporting
/// ``DesktopDelegate/isSingleInstance``).
///
/// The first instance claims the application's identifier as a D-Bus bus name and exports an object with an `Open`
/// method. Later instances call `Open` with their launch URIs and Wayland activation token, then exit.
///
/// `GApplication` is not used directly because SwiftDuet creates its `GtkApplication` before the app provides its
/// identifier, and a separate `GApplication` would not forward activation tokens. All methods run on ``GTKThread``.
enum GTKInstanceChannel {
    /// Outcome of attempting to claim the application's bus name.
    enum Claim {
        /// This instance claimed the bus name and will receive URIs from later instances.
        case first
        /// Another instance already owns the bus name and received this instance's launch URIs.
        case forwarded
        /// No session bus is available or the owning instance failed to respond; continue independently.
        case alone
    }

    /// Exported D-Bus object path.
    static let path = "/org/swiftduet/Instance"
    /// Exported D-Bus interface name.
    static let interfaceName = "org.swiftduet.Instance"

    /// `DBUS_NAME_FLAG_DO_NOT_QUEUE`: fail immediately if another connection owns the name.
    private static let doNotQueue: UInt32 = 4
    /// `DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER` and `DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER`.
    private static let ownerReplies: Set<UInt32> = [1, 4]
    /// Timeout in milliseconds when forwarding launch URIs to the first instance.
    private static let forwardingTimeout: Int32 = 10000

    /// Parsed D-Bus introspection metadata for `interfaceName`.
    private nonisolated(unsafe) static let interfaceInfo = DBus.interface(interfaceName, in: """
    <node>
      <interface name="org.swiftduet.Instance">
        <method name="Open">
          <arg name="uris" type="as" direction="in"/>
          <arg name="activationToken" type="s" direction="in"/>
        </method>
      </interface>
    </node>
    """)

    /// Callback receiving URLs forwarded from subsequent instances (invoked on ``GTKThread``).
    private nonisolated(unsafe) static var receive: (@Sendable ([URL]) -> Void)?
    /// Most recent Wayland `XDG_ACTIVATION_TOKEN` forwarded by a later instance, consumed on next window activation.
    private nonisolated(unsafe) static var activationToken: String?

    /// Claims the bus name `identifier`, or forwards `uris` and `activationToken` to the running first instance.
    ///
    /// - Parameters:
    ///   - identifier: Valid D-Bus bus name for the application.
    ///   - connection: D-Bus session connection (defaults to ``DBus/sessionBus``), or `nil` if unavailable. The object
    /// and bus name remain registered for the connection's lifetime.
    ///   - uris: Launch URIs from the command line.
    ///   - activationToken: Wayland activation token from the launching environment, if present.
    ///   - receive: Callback invoked on ``GTKThread`` with URLs sent by later instances if this process is first.
    /// - Returns: Outcome of the claim attempt.
    static func claim(
        _ identifier: String,
        on connection: OpaquePointer? = DBus.sessionBus,
        opening uris: [String],
        activationToken: String?,
        receive: @escaping @Sendable ([URL]) -> Void
    ) -> Claim {
        precondition(GTKThread.isCurrent, "SwiftDuet: the application's instances meet on GTK's thread")
        guard let connection else {
            return .alone
        }
        // Register the object before requesting the bus name so incoming calls never race ahead of registration.
        var vtable = GDBusInterfaceVTable()
        vtable.method_call = handleInstanceCall
        var error: UnsafeMutablePointer<GError>?
        let registration = g_dbus_connection_register_object(connection, path, interfaceInfo, &vtable, nil, nil, &error)
        guard registration != 0 else {
            SDLogger.swiftDuet.warning(
                "The application's instances can't meet on D-Bus: \(takeMessage(of: error) ?? "")"
            )
            return .alone
        }
        guard let reply = DBus.callAndWait(
            connection,
            destination: "org.freedesktop.DBus",
            path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus",
            method: "RequestName",
            parameters: DBusValue.tuple([DBusValue.string(identifier), DBusValue.uint32(doNotQueue)])
        ) else {
            SDLogger.swiftDuet.warning("The application's instances can't meet on D-Bus: \(identifier) can't be owned")
            g_dbus_connection_unregister_object(connection, registration)
            return .alone
        }
        let answer = DBusValue.uint32(in: reply, at: 0)
        g_variant_unref(reply)
        if ownerReplies.contains(answer) {
            self.receive = receive
            return .first
        }
        g_dbus_connection_unregister_object(connection, registration)
        guard let sent = DBus.callAndWait(
            connection,
            destination: identifier,
            path: path,
            interface: interfaceName,
            method: "Open",
            parameters: DBusValue.tuple([DBusValue.strings(uris), DBusValue.string(activationToken ?? "")]),
            timeout: forwardingTimeout
        ) else {
            SDLogger.swiftDuet.warning(
                "The instance of the application that owns \(identifier) on D-Bus didn't answer, so this one runs too"
            )
            return .alone
        }
        g_variant_unref(sent)
        return .forwarded
    }

    /// Returns and clears the most recent forwarded Wayland activation token so the next activated window can take
    /// focus.
    static func takeActivationToken() -> String? {
        defer { activationToken = nil }
        return activationToken
    }

    /// Handles an incoming `Open` call by saving its activation token and forwarding its URLs.
    fileprivate static func open(_ parameters: OpaquePointer) {
        let token = DBusValue.string(in: parameters, at: 1)
        if !token.isEmpty {
            activationToken = token
        }
        let urls = DBusValue.strings(in: parameters, at: 0).compactMap { URL(string: $0) }
        receive?(urls)
    }
}

// MARK: - Handlers

/// `GDBusInterfaceMethodCallFunc` handler for the exported instance channel object.
private func handleInstanceCall(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ method: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ invocation: OpaquePointer?,
    _ data: gpointer?
) {
    guard let invocation else {
        return
    }
    guard let method, String(cString: method) == "Open", let parameters else {
        g_dbus_method_invocation_return_dbus_error(invocation, "org.freedesktop.DBus.Error.UnknownMethod", "No method")
        return
    }
    // Reply immediately so the launching instance does not wait on main-actor URL handling.
    g_dbus_method_invocation_return_value(invocation, nil)
    GTKInstanceChannel.open(parameters)
}
