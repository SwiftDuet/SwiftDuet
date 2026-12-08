import CGTK
import Foundation

// MARK: - GTKInstanceChannel

/// How the instances of an application with ``DesktopDelegate/isSingleInstance`` find each other on Linux: through the
/// session's D-Bus, on which the first instance owns the application's identifier as a bus name, and exports an object
/// whose method `Open` each later instance calls with the URIs that it was launched to open and its token of
/// activation, before it ends.
///
/// GLib's `GApplication` does the same, but SwiftDuet's GTK application has no identifier, since it exists before the
/// application can give one, and a `GApplication` of SwiftDuet's own wouldn't pass the token on. Everything here runs
/// on GTK's thread, where GLib calls the object's method.
enum GTKInstanceChannel {
    /// What claiming the identifier did.
    enum Claim {
        /// This instance owns the identifier, and receives what later ones open.
        case first
        /// Another instance owns it, and received what this one was launched to open.
        case forwarded
        /// Neither: there's no session bus, or the other instance didn't answer. This instance runs on its own.
        case alone
    }

    /// The object's path.
    static let path = "/org/swiftduet/Instance"
    /// The object's interface.
    static let interfaceName = "org.swiftduet.Instance"

    /// `DBUS_NAME_FLAG_DO_NOT_QUEUE`: the request fails at once if another program owns the name.
    private static let doNotQueue: UInt32 = 4
    /// `DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER` and `DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER`.
    private static let ownerReplies: Set<UInt32> = [1, 4]
    /// How long a later instance waits for the first one to answer, in milliseconds.
    private static let forwardingTimeout: Int32 = 10000

    /// The description of the interface.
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

    /// What receives the URLs that later instances open, while this one is the first.
    private nonisolated(unsafe) static var receive: (@Sendable ([URL]) -> Void)?
    /// The token of activation that a later instance gave last, until a window takes it.
    private nonisolated(unsafe) static var activationToken: String?

    /// Makes this instance the first one, if no other is, or else gives the first one what this one was launched to
    /// open.
    ///
    /// - Parameters:
    ///   - identifier: The application's identifier, a valid bus name.
    ///   - connection: The connection to the session bus, the one that GLib shares in the process by default, or `nil`
    ///     if there's none. The object and the name stay on it until it closes.
    ///   - uris: The URIs that this instance was launched to open.
    ///   - activationToken: The token of activation that this instance was launched with, if it was given one.
    ///   - receive: What receives the URLs that later instances open, if this one is the first. It's called on GTK's
    ///     thread.
    /// - Returns: What the claim did.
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
        // The object exists before the name, so that a later instance that finds the name finds the object.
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

    /// Takes the token of activation that a later instance gave last, if it gave one, so that the next window that is
    /// activated can have the focus on Wayland.
    static func takeActivationToken() -> String? {
        defer { activationToken = nil }
        return activationToken
    }

    /// Answers a call of `Open`: keeps the token, and passes the URLs on.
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

/// The `GDBusInterfaceMethodCallFunc` of the instance's object.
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
    // The later instance waits for the answer, so it's given first.
    g_dbus_method_invocation_return_value(invocation, nil)
    GTKInstanceChannel.open(parameters)
}
