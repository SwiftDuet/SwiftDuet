import CGTK
import Foundation

// MARK: - PortalAppearance

/// Reads the desktop's colour scheme from the XDG desktop portal's settings, and listens to its changes.
///
/// The portal gives it as `color-scheme` in the `org.freedesktop.appearance` namespace: 0 for no preference, 1 for
/// dark and 2 for light. Without a session bus or a portal, there is none, and the application is light.
enum PortalAppearance {
    /// The portal's bus name.
    static let service = "org.freedesktop.portal.Desktop"
    /// The object path of the portal's interfaces.
    static let path = "/org/freedesktop/portal/desktop"
    /// The portal's interface that reads the desktop's settings and tells of their changes.
    static let interface = "org.freedesktop.portal.Settings"
    /// The namespace of the appearance settings.
    static let namespace = "org.freedesktop.appearance"
    /// The key of the colour scheme in ``namespace``.
    static let key = "color-scheme"

    /// Reads the desktop's colour scheme from the portal, starting the portal if it isn't running, or returns `nil` if
    /// there is no session bus, no portal, or no such setting.
    ///
    /// Asks with `ReadOne`, which portals since version 2 have, and else with the older `Read`, which wraps the value
    /// in one variant more. GDBus connections are thread-safe, so it can be called on any thread.
    static func read() -> Appearance? {
        guard let bus = DBus.sessionBus else {
            return nil
        }
        for method in ["ReadOne", "Read"] {
            let parameters = DBusValue.tuple([DBusValue.string(namespace), DBusValue.string(key)])
            var error: UnsafeMutablePointer<GError>?
            let reply = g_dbus_connection_call_sync(
                bus,
                service,
                path,
                interface,
                method,
                parameters,
                nil,
                CGTKDBusCallNone,
                1000,
                nil,
                &error
            )
            _ = takeMessage(of: error)
            guard let reply else {
                continue
            }
            defer { g_variant_unref(reply) }
            if let scheme = DBusValue.child(of: reply, at: 0, colourScheme(in:)) {
                return Appearance(portalColorScheme: scheme)
            }
        }
        return nil
    }

    /// Calls `sink` on the GTK thread with the new appearance whenever the portal tells of a change of the colour
    /// scheme. Does nothing without a session bus.
    ///
    /// The subscription is made on the GTK thread, whose main context GLib runs, so that GDBus calls the handler there;
    /// it lasts until the process exits.
    ///
    /// - Parameter sink: Callback receiving each new appearance.
    static func observe(_ sink: @escaping @Sendable (Appearance) -> Void) {
        GTKThread.post {
            guard let bus = DBus.sessionBus else {
                return
            }
            _ = g_dbus_connection_signal_subscribe(
                bus,
                service,
                interface,
                "SettingChanged",
                path,
                namespace,
                CGTKDBusSignalNone,
                settingChanged,
                Unmanaged.passRetained(AppearanceSink(sink)).toOpaque(),
                nil
            )
        }
    }

    /// The `u` colour scheme in `value`, unwrapping any variants around it, or `nil` if it holds no `u`.
    static func colourScheme(in value: OpaquePointer) -> UInt32? {
        let type = String(cString: g_variant_get_type_string(value))
        if type == "v" {
            let inner = g_variant_get_variant(value)!
            defer { g_variant_unref(inner) }
            return colourScheme(in: inner)
        }
        return type == "u" ? g_variant_get_uint32(value) : nil
    }
}

extension Appearance {
    /// Creates the appearance of the portal's `color-scheme`: dark for 1, and light for 0 (no preference), 2 and any
    /// value that a later portal may add.
    ///
    /// - Parameter scheme: The value of the portal's `color-scheme` setting.
    init(portalColorScheme scheme: UInt32) {
        self = scheme == 1 ? .dark : .light
    }
}

// MARK: - AppearanceSink

/// Holds the callback of ``PortalAppearance/observe(_:)`` for the signal's handler, for as long as the process runs.
private final class AppearanceSink: Sendable {
    /// Callback receiving each new appearance.
    let send: @Sendable (Appearance) -> Void

    /// Wraps `send`.
    init(_ send: @escaping @Sendable (Appearance) -> Void) {
        self.send = send
    }
}

/// The `GDBusSignalCallback` of the portal's `SettingChanged` signal in the appearance namespace, whose data is the
/// retained ``AppearanceSink``; passes on a change of the colour scheme, and ignores the other keys.
private func settingChanged(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ signal: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ data: gpointer?
) {
    // The signal's arguments are `(ssv)`: the namespace, the key and the new value.
    guard let parameters, let data, DBusValue.count(of: parameters) == 3,
          DBusValue.string(in: parameters, at: 0) == PortalAppearance.namespace,
          DBusValue.string(in: parameters, at: 1) == PortalAppearance.key,
          let scheme = DBusValue.child(of: parameters, at: 2, PortalAppearance.colourScheme(in:)) else {
        return
    }
    Unmanaged<AppearanceSink>.fromOpaque(data).takeUnretainedValue().send(Appearance(portalColorScheme: scheme))
}
