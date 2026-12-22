@testable import SwiftDuet
import CGTK
import Foundation
import Testing

/// What the desktop's notification server is given for a notification, and what a click gives back.
struct NotificationServerTests {
    /// A notification with a button and text that looks like markup.
    private let notification = UserNotification(
        id: "1",
        title: "A <b>",
        body: "1 < 2 & 3",
        actions: [UserNotificationAction(id: "default", title: "Show")]
    )

    @Test func aServerWithActionsAndMarkup() {
        withParameters(["actions", "body-markup"]) { parameters in
            #expect(String(cString: g_variant_get_type_string(parameters)) == "(susssasa{sv}i)")
            #expect(DBusValue.uint32(in: parameters, at: 1) == 7)
            #expect(DBusValue.string(in: parameters, at: 3) == "A <b>")
            #expect(DBusValue.string(in: parameters, at: 4) == "1 &lt; 2 &amp; 3")
            // A button with the key of the notification itself is told apart from it.
            #expect(
                DBusValue.strings(in: parameters, at: 5)
                    == ["default", PlatformApplication.name, "button:default", "Show"]
            )
        }
    }

    @Test func aServerWithoutThem() {
        withParameters([]) { parameters in
            #expect(DBusValue.string(in: parameters, at: 4) == "1 < 2 & 3")
            #expect(DBusValue.strings(in: parameters, at: 5) == [])
        }
    }

    @Test(arguments: [true, false]) func sound(plays: Bool) {
        withParameters(of: notification.playsSound(plays), []) { parameters in
            let printed = g_variant_print(parameters, 0)!
            defer { g_free(printed) }
            let text = String(cString: printed)
            // GNOME makes no sound unless the notification names one.
            #expect(text.contains("'sound-name': <'message-new-instant'>") == plays)
            #expect(text.contains("'suppress-sound': <true>") == !plays)
        }
    }

    @Test func actions() {
        #expect(NotificationServer.action(forKey: "default") == .open)
        #expect(NotificationServer.action(forKey: "button:default") == .button("default"))
        #expect(NotificationServer.action(forKey: "other") == nil)
    }

    @Test func postedNotifications() {
        let posted = PostedNotifications()
        #expect(posted.number(of: "1") == 0)
        posted.insert(notification, number: 3)
        #expect(posted.number(of: "1") == 3)
        #expect(posted[3]?.id == "1")
        // The server may give a notification that replaces another a new number.
        posted.insert(notification, number: 4)
        #expect(posted[3] == nil)
        #expect(posted.remove("1") == 4)
        #expect(posted.remove("1") == nil)
        posted.insert(notification, number: 5)
        #expect(posted.removeAll() == [5])
        #expect(posted[5] == nil)
    }

    /// Runs `body` with the arguments of `Notify` for `other`, or for ``notification``, in place of number 7.
    private func withParameters(
        of other: UserNotification? = nil,
        _ capabilities: Set<String>,
        _ body: (OpaquePointer) -> Void
    ) {
        let parameters = g_variant_ref_sink(
            NotificationServer.parameters(
                for: other ?? notification,
                applicationID: "org.example.Editor",
                replacing: 7,
                capabilities: capabilities
            )
        )!
        defer { g_variant_unref(parameters) }
        body(parameters)
    }
}
