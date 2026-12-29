import CGTK
import Foundation

// MARK: - DesktopPortal

/// The XDG desktop portal, the service that every sandbox reaches, and through which an application in a Flatpak uses
/// the desktop's other services.
enum DesktopPortal {
    /// The portal's bus name.
    static let service = "org.freedesktop.portal.Desktop"
    /// The object path of the portal's interfaces.
    static let path = "/org/freedesktop/portal/desktop"

    /// What the portal says of one of its interfaces.
    enum Support: Equatable {
        /// It has this version of the interface.
        case version(UInt32)
        /// There's no portal, or it doesn't have the interface, since nothing in the desktop provides it.
        case missing
        /// It didn't answer, with GLib's message.
        case failed(String)
    }

    /// Calls `method` of the portal's `interface`, starting the portal if it isn't running, and waits for the answer.
    ///
    /// GDBus connections are thread-safe, so it can be called on any thread; GTK's would freeze the windows meanwhile.
    ///
    /// - Parameters:
    ///   - method: Method name.
    ///   - interface: Interface defining the method.
    ///   - parameters: Tuple `GVariant` of arguments.
    ///   - path: Object path that has the interface, such as that of a request.
    ///   - connection: Connection to the session bus.
    /// - Returns: The reply, which the caller must unref, or the error, with the name that D-Bus gives it, or `nil` if
    ///   it isn't one that came by D-Bus.
    static func call(
        _ method: String,
        of interface: String,
        _ parameters: OpaquePointer,
        at path: String = path,
        on connection: OpaquePointer? = DBus.sessionBus
    ) -> (reply: OpaquePointer?, errorName: String?, message: String) {
        var error: UnsafeMutablePointer<GError>?
        let reply = g_dbus_connection_call_sync(
            connection,
            service,
            path,
            interface,
            method,
            parameters,
            nil,
            CGTKDBusCallNone,
            5000,
            nil,
            &error
        )
        let name = error.flatMap { g_dbus_error_get_remote_error($0) }.map { remote in
            defer { g_free(remote) }
            return String(cString: remote)
        }
        return (reply, name, takeMessage(of: error) ?? "")
    }

    /// Asks the portal which version of `interface` it has.
    static func support(for interface: String) -> Support {
        let parameters = DBusValue.tuple([DBusValue.string(interface), DBusValue.string("version")])
        let answer = call("Get", of: DBus.propertiesInterface, parameters)
        guard let reply = answer.reply else {
            return answer.errorName == nil ? .failed(answer.message) : .missing
        }
        defer { g_variant_unref(reply) }
        return DBusValue.child(of: reply, at: 0) { boxed in
            let version = g_variant_get_variant(boxed)!
            defer { g_variant_unref(version) }
            return .version(g_variant_get_uint32(version))
        }
    }
}
