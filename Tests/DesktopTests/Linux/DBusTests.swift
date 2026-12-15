@testable import SwiftDuet
import CGTK
import Testing

/// The session bus that SwiftDuet shares in the process.
struct DBusTests {
    /// The connection stays open and usable after it's handed out, even when nothing else in the process holds it,
    /// since GLib holds the shared connection only weakly.
    @Test func sessionBusStaysOpen() throws {
        let connection = try #require(DBus.sessionBus)
        #expect(g_dbus_connection_is_closed(connection) == 0)
        let reply = try #require(DBus.callAndWait(
            connection,
            destination: "org.freedesktop.DBus",
            path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus",
            method: "GetId",
            parameters: nil
        ))
        g_variant_unref(reply)
        #expect(DBus.sessionBus == connection)
    }
}
