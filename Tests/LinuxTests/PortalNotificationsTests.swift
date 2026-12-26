@testable import SwiftDuet
import CGTK
import Foundation
import Testing

/// What the desktop's portal is given for a notification, and what a click gives back.
struct PortalNotificationsTests {
    /// A notification with two buttons and data of its own.
    private let notification = UserNotification(
        id: "sync",
        title: "Sync <finished>",
        body: "1 < 2 & 3",
        actions: [
            UserNotificationAction(id: "show me", title: "Show"),
            UserNotificationAction(id: "open", title: "Open"),
        ],
        userInfo: ["token": "secret"]
    )

    // MARK: Content

    @Test func theFirstVersionGetsOnlyTheKeysThatItKnows() {
        #expect(content(version: 1) == """
        {'title': <'Sync <finished>'>, 'body': <'1 < 2 & 3'>, 'priority': <'normal'>, 'default-action': <'open'>, \
        'buttons': <[{'label': <'Show'>, 'action': <'button-0'>}, {'label': <'Open'>, 'action': <'button-1'>}]>}
        """)
    }

    @Test func theSecondVersionGetsTheSound() {
        #expect(content(version: 2).hasSuffix(", 'sound': <'default'>}"))
        #expect(content(of: notification.playsSound(false), version: 2).hasSuffix(", 'sound': <'silent'>}"))
    }

    @Test func thePortalNeverGetsTheApplicationsData() {
        for version: UInt32 in [1, 2] {
            let text = content(version: version)
            // Some portals repeat to every program on the bus what they're given with an action.
            for word in ["token", "secret", "show me", "sync"] {
                #expect(!text.contains(word))
            }
        }
    }

    @Test func theImageIsAnIconOfBytes() {
        let text = content(version: 1, image: Data([1, 2]))
        #expect(text.hasSuffix(", 'icon': <('bytes', <[byte 0x01, 0x02]>)>}"))
    }

    @Test func actionsHaveNamesThatGLibTakes() {
        #expect(g_action_name_is_valid(PortalNotifications.defaultAction) != 0)
        #expect(g_action_name_is_valid(PortalNotifications.buttonPrefix + "0") != 0)
    }

    // MARK: Images

    @Test(arguments: [(40, 10, 40), (10, 40, 40), (1024, 256, 512), (3, 3, 3)])
    func anImageBecomesASquareThatThePortalTakes(width: Int32, height: Int32, side: Int32) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (source, result) = (directory.appendingPathComponent("a b.png"), directory.appendingPathComponent("b.png"))
        let red = try #require(gdk_pixbuf_new(GDK_COLORSPACE_RGB, 0, 8, width, height))
        gdk_pixbuf_fill(red, 0xFF00_00FF)
        #expect(gdk_pixbuf_savev(red, source.path, "png", nil, nil, nil) != 0)
        g_object_unref(UnsafeMutableRawPointer(red))

        try #require(PortalNotifications.squareImage(at: source)).write(to: result)
        let square = try #require(gdk_pixbuf_new_from_file(result.path, nil))
        defer { g_object_unref(UnsafeMutableRawPointer(square)) }
        #expect(gdk_pixbuf_get_width(square) == side)
        #expect(gdk_pixbuf_get_height(square) == side)
        #expect(pixel(of: square, x: side / 2, y: side / 2) == [255, 0, 0, 255])
        // The first corner is of the image only when it was square already.
        #expect(pixel(of: square, x: 0, y: 0)[3] == (width == height ? 255 : 0))
    }

    @Test func aFileThatIsNoImageGivesNone() {
        #expect(PortalNotifications.squareImage(at: URL(fileURLWithPath: "/etc/passwd")) == nil)
        #expect(PortalNotifications.squareImage(at: URL(string: "https://example.org/a.png")!) == nil)
    }

    // MARK: Responses

    @Test func aClickGivesBackTheNotificationsDataFromMemory() throws {
        let posted = PortalPostedNotifications()
        let (name, previous) = posted.insert(notification)
        #expect(previous == nil)
        #expect(!name.contains("sync"))
        let open = try #require(posted.response(to: "open", of: name))
        #expect(open.notificationID == "sync")
        #expect(open.action == .open)
        #expect(open.userInfo == ["token": "secret"])
        #expect(posted.response(to: "button-0", of: name)?.action == .button("show me"))
        #expect(posted.response(to: "button-1", of: name)?.action == .button("open"))
    }

    @Test func clicksOnOtherApplicationsNotificationsAreIgnored() {
        let posted = PortalPostedNotifications()
        let name = posted.insert(notification).name
        #expect(posted.response(to: "open", of: "sync") == nil)
        #expect(posted.response(to: "open", of: UUID().uuidString) == nil)
        for action in ["button-2", "button--1", "button-", "other"] {
            #expect(posted.response(to: action, of: name) == nil)
        }
    }

    @Test func aNotificationKeepsItsNameWhenItIsReplaced() throws {
        let posted = PortalPostedNotifications()
        let name = posted.insert(notification).name
        let (second, previous) = posted.insert(UserNotification(id: "sync", title: "Again"))
        #expect(second == name)
        #expect(posted.response(to: "open", of: name)?.userInfo == [:])
        // As when the portal refuses the second.
        posted.restore(previous, name: name)
        #expect(posted.response(to: "open", of: name)?.userInfo == ["token": "secret"])
        #expect(posted.remove("sync") == name)
        #expect(posted.remove("sync") == nil)
        #expect(posted.response(to: "open", of: name) == nil)
        let other = posted.insert(notification).name
        #expect(other != name)
        #expect(posted.removeAll() == [other])
    }

    @Test func theActivationTokenIsFoundWhereverItIs() {
        let data = { DBusValue.variant(DBusValue.dictionary([("activation-token", DBusValue.string("abc"))])) }
        #expect(token(in: []) == nil)
        #expect(token(in: [data()]) == "abc")
        #expect(token(in: [DBusValue.variant(DBusValue.string("target")), data()]) == "abc")
        #expect(token(in: [DBusValue.variant(DBusValue.dictionary([("other", DBusValue.string("abc"))]))]) == nil)
    }

    // MARK: Helpers

    /// What the portal is given for `other`, or for ``notification``, as GLib prints it.
    private func content(of other: UserNotification? = nil, version: UInt32, image: Data? = nil) -> String {
        let value = g_variant_ref_sink(
            PortalNotifications.content(of: other ?? notification, version: version, image: image)
        )!
        defer { g_variant_unref(value) }
        let printed = g_variant_print(value, 0)!
        defer { g_free(printed) }
        return String(cString: printed)
    }

    /// The activation token in an `ActionInvoked` whose last argument has `values`.
    private func token(in values: [OpaquePointer]) -> String? {
        let parameters = g_variant_ref_sink(DBusValue.tuple([
            DBusValue.string("name"),
            DBusValue.string("open"),
            DBusValue.array(of: "v", values),
        ]))!
        defer { g_variant_unref(parameters) }
        return PortalNotifications.activationToken(in: parameters)
    }

    /// The red, green, blue and alpha of a pixel of `image`, which has all four.
    private func pixel(of image: OpaquePointer, x: Int32, y: Int32) -> [UInt8] {
        let start = Int(y * gdk_pixbuf_get_rowstride(image) + x * 4)
        let pixels = gdk_pixbuf_read_pixels(image)!
        return (start ..< start + 4).map { pixels[$0] }
    }
}
