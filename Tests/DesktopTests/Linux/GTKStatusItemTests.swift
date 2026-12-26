@testable import SwiftDuet
import CGTK
import Foundation
import Testing

/// A status item whose icon, tool tip, menu and window follow its properties, and whose items record their choice.
@MainActor
private final class BusStatusItem: StatusItem {
    var toolTipText: String? = "Syncing"
    var hasMenu = true
    var isPaused = false
    var shownWindowValue: Window?
    private(set) var chosen: [String] = []

    override var icon: StatusItemIcon {
        StatusItemIcon().gtk { $0.themeName = "weather-overcast-symbolic" }
    }

    override var toolTip: String? {
        toolTipText
    }

    override var menu: Menu? {
        guard hasMenu else {
            return nil
        }
        return Menu {
            MenuItem("&Pause", shortcut: "p") { self.chosen.append("Pause") }.checked(isPaused)
            MenuItem.separator
            MenuItem("&Disabled") { self.chosen.append("Disabled") }.enabled(false)
            Menu("&More") {
                MenuItem("&Log") { self.chosen.append("Log") }
            }
        }
    }

    override var window: Window? {
        shownWindowValue
    }
}

/// A status item whose icon is only a PNG image.
@MainActor
private final class PNGStatusItem: StatusItem {
    let png: Data

    init(_ png: Data) {
        self.png = png
    }

    override var icon: StatusItemIcon {
        .png(png)
    }
}

/// A connection of the tests' own to the session bus, which calls the item as a panel would, from the main thread,
/// while GTK's thread answers.
private final class Panel {
    /// The connection, closed when the panel goes.
    private let connection: OpaquePointer

    /// Connects to the session bus, or returns `nil` if there's none.
    init?() {
        var error: UnsafeMutablePointer<GError>?
        guard let address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, nil, &error) else {
            _ = takeMessage(of: error)
            return nil
        }
        defer { g_free(address) }
        guard let connection = g_dbus_connection_new_for_address_sync(
            address,
            CGTKDBusMessageBusClient,
            nil,
            nil,
            &error
        ) else {
            _ = takeMessage(of: error)
            return nil
        }
        g_dbus_connection_set_exit_on_close(connection, 0)
        self.connection = connection
    }

    deinit {
        g_dbus_connection_close_sync(connection, nil, nil)
        g_object_unref(UnsafeMutableRawPointer(connection))
    }

    /// Calls a method and returns its answer as GLib prints it, such as `(true,)`, or `nil` if the call failed.
    func call(
        _ destination: String,
        _ path: String,
        _ interface: String,
        _ method: String,
        _ parameters: [OpaquePointer] = []
    ) -> String? {
        var error: UnsafeMutablePointer<GError>?
        guard let answer = g_dbus_connection_call_sync(
            connection,
            destination,
            path,
            interface,
            method,
            DBusValue.tuple(parameters),
            nil,
            CGTKDBusCallNone,
            5000,
            nil,
            &error
        ) else {
            _ = takeMessage(of: error)
            return nil
        }
        defer { g_variant_unref(answer) }
        guard let text = g_variant_print(answer, 0) else {
            return nil
        }
        defer { g_free(text) }
        return String(cString: text)
    }

    /// A property of the item's StatusNotifierItem, as GLib prints it.
    func itemProperty(_ name: String, of item: String) -> String? {
        call(
            item,
            "/StatusNotifierItem",
            "org.freedesktop.DBus.Properties",
            "Get",
            [DBusValue.string("org.kde.StatusNotifierItem"), DBusValue.string(name)]
        )
    }

    /// The layout of the item's menu, as GLib prints it.
    func layout(of item: String) -> String? {
        call(
            item,
            "/MenuBar",
            "com.canonical.dbusmenu",
            "GetLayout",
            [DBusValue.int32(0), DBusValue.int32(-1), DBusValue.strings([])]
        )
    }

    /// Clicks an item of the menu, as the panel does when the user chooses it.
    func click(_ id: Int32, of item: String) -> String? {
        call(
            item,
            "/MenuBar",
            "com.canonical.dbusmenu",
            "Event",
            [
                DBusValue.int32(id),
                DBusValue.string("clicked"),
                DBusValue.variant(DBusValue.int32(0)),
                DBusValue.uint32(0),
            ]
        )
    }

    /// Whether a bus name has an owner.
    func hasOwner(_ name: String) -> Bool {
        call(
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "NameHasOwner",
            [DBusValue.string(name)]
        ) == "(true,)"
    }
}

extension ScreenTests {
    /// Exports status items on the session bus, and calls them as a panel would.
    @MainActor
    @Suite(.serialized)
    struct GTKStatusItemTests {
        /// Attaches `item`, passes a panel and the item's bus name to `body`, and detaches it.
        private func withItem(
            _ item: BusStatusItem,
            _ body: (Panel, String) async throws -> Void
        ) async throws {
            Session.prepare()
            let panel = try #require(Panel())
            Desktop.shared.attach(item)
            defer { Desktop.shared.detach(item) }
            let name = try #require(item.native?.statusItem?.busName)
            #expect(await wait { panel.hasOwner(name) })
            try await body(panel, name)
        }

        @Test func itExportsTheStatusNotifierItem() async throws {
            try await withItem(BusStatusItem()) { panel, name in
                #expect(name.hasPrefix("org.kde.StatusNotifierItem-\(getpid())-"))
                #expect(panel.itemProperty("IconName", of: name) == "(<'weather-overcast-symbolic'>,)")
                #expect(panel.itemProperty("Status", of: name) == "(<'Active'>,)")
                #expect(panel.itemProperty("Title", of: name) == "(<'Syncing'>,)")
                #expect(panel.itemProperty("ToolTip", of: name) == "(<('', @a(iiay) [], 'Syncing', '')>,)")
                #expect(panel.itemProperty("ItemIsMenu", of: name) == "(<true>,)")
                #expect(panel.itemProperty("Menu", of: name) == "(<objectpath '/MenuBar'>,)")
            }
        }

        @Test func theMenuHasTheItemsAndRunsTheirActions() async throws {
            let item = BusStatusItem()
            item.isPaused = true
            try await withItem(item) { panel, name in
                let layout = try #require(panel.layout(of: name))
                #expect(layout.contains("'label': <'_Pause'>"))
                #expect(layout.contains("'toggle-type': <'checkmark'>, 'toggle-state': <1>"))
                #expect(layout.contains("'shortcut': <[['Control', 'p']]>"))
                #expect(layout.contains("'type': <'separator'>"))
                #expect(layout.contains("'label': <'_Disabled'>, 'enabled': <false>"))
                #expect(layout.contains("'children-display': <'submenu'>, 'label': <'_More'>"))
                #expect(layout.contains("'label': <'_Log'>"))

                let ids = Self.ids(in: layout)
                let pause = try #require(ids["_Pause"])
                let disabled = try #require(ids["_Disabled"])
                let log = try #require(ids["_Log"])
                #expect(panel.click(disabled, of: name) == "()")
                #expect(panel.click(pause, of: name) == "()")
                #expect(panel.click(log, of: name) == "()")
                #expect(await wait { item.chosen.count == 2 })
                #expect(item.chosen == ["Pause", "Log"])
                #expect(panel.click(9999, of: name) == nil)
            }
        }

        @Test func changesReachThePanel() async throws {
            let item = BusStatusItem()
            try await withItem(item) { panel, name in
                let before = try #require(panel.layout(of: name))
                item.toolTipText = "Paused"
                item.isPaused = true
                item.update()
                #expect(await wait { panel.itemProperty("Title", of: name) == "(<'Paused'>,)" })
                let after = try #require(panel.layout(of: name))
                #expect(Self.revision(of: after) == Self.revision(of: before) + 1)

                item.toolTipText = nil
                item.hasMenu = false
                item.update()
                #expect(await wait { panel.itemProperty("Menu", of: name) == "(<objectpath '/NO_DBUSMENU'>,)" })
                #expect(panel.itemProperty("ItemIsMenu", of: name) == "(<false>,)")
                #expect(panel.itemProperty("Title", of: name) == "(<'\(PlatformApplication.name)'>,)")
            }
        }

        @Test func clicksShowAndHideTheWindow() async throws {
            let item = BusStatusItem()
            let window = PageWindow(page: LiteralPage(html: "<!doctype html>"), size: Size(width: 200, height: 120))
            item.shownWindowValue = window
            try await withItem(item) { panel, name in
                #expect(panel.itemProperty("ItemIsMenu", of: name) == "(<false>,)")
                #expect(window.isAttached && !window.isVisible)
                let activate = { panel.call(name, "/StatusNotifierItem", "org.kde.StatusNotifierItem", "Activate", [
                    DBusValue.int32(0),
                    DBusValue.int32(0),
                ]) }
                #expect(activate() == "()")
                #expect(await wait { window.isVisible })
                #expect(activate() == "()")
                #expect(await wait { !window.isVisible })

                item.hasMenu = false
                item.update()
                let contextMenu = panel.call(
                    name,
                    "/StatusNotifierItem",
                    "org.kde.StatusNotifierItem",
                    "ContextMenu",
                    [DBusValue.int32(0), DBusValue.int32(0)]
                )
                #expect(contextMenu == "()")
                #expect(await wait { window.isVisible })
            }
            #expect(!window.isAttached)
        }

        @Test func pngImagesBecomeARGBPixmaps() async throws {
            let png = try #require(Self.png(width: 2, height: 1, rgba: [255, 0, 0, 255, 0, 0, 255, 128]))
            let item = BusStatusItem()
            try await withItem(item) { panel, name in
                #expect(panel.itemProperty("IconPixmap", of: name) == "(<@a(iiay) []>,)")
            }
            let pngItem = PNGStatusItem(png)
            Desktop.shared.attach(pngItem)
            defer { Desktop.shared.detach(pngItem) }
            let panel = try #require(Panel())
            let name = try #require(pngItem.native?.statusItem?.busName)
            #expect(await wait { panel.hasOwner(name) })
            #expect(panel.itemProperty("IconName", of: name) == "(<''>,)")
            #expect(
                panel.itemProperty("IconPixmap", of: name)
                    == "(<[(2, 1, [byte 0xff, 0xff, 0x00, 0x00, 0x80, 0x00, 0x00, 0xff])]>,)"
            )
            #expect(panel.itemProperty("Status", of: name) == "(<'Active'>,)")
        }

        @Test func detachingTakesTheNameAway() async throws {
            Session.prepare()
            let panel = try #require(Panel())
            let item = BusStatusItem()
            Desktop.shared.attach(item)
            let name = try #require(item.native?.statusItem?.busName)
            #expect(await wait { panel.hasOwner(name) })
            let owner = try #require(panel.call(
                "org.freedesktop.DBus",
                "/org/freedesktop/DBus",
                "org.freedesktop.DBus",
                "GetNameOwner",
                [DBusValue.string(name)]
            )?.firstMatch(of: /'([^']+)'/).map { String($0.1) })
            Desktop.shared.detach(item)
            #expect(await wait { !panel.hasOwner(name) })
            // The item's own connection closes too.
            #expect(await wait { !panel.hasOwner(owner) })
        }

        @Test func theWatcherKnowsTheItem() async throws {
            try await withItem(BusStatusItem()) { panel, name in
                guard StatusItem.isAvailable else {
                    return
                }
                #expect(await wait {
                    panel.call(
                        "org.kde.StatusNotifierWatcher",
                        "/StatusNotifierWatcher",
                        "org.freedesktop.DBus.Properties",
                        "Get",
                        [
                            DBusValue.string("org.kde.StatusNotifierWatcher"),
                            DBusValue.string("RegisteredStatusNotifierItems"),
                        ]
                    )?.contains(name) == true
                })
            }
        }

        /// In a Flatpak, whose sandbox lets the application claim no other name.
        @Test func withoutClaimingANameTheItemHasThatOfItsConnection() async throws {
            Session.prepare()
            let panel = try #require(Panel())
            let item = try #require(GTKThread.sync {
                GTKStatusItem(GTKStatusItem.Content(themeName: "folder"), claimsName: false) { _ in }
            })
            let name = item.busName
            #expect(name.hasPrefix(":"))
            #expect(panel.itemProperty("IconName", of: name) == "(<'folder'>,)")
            if StatusItem.isAvailable {
                #expect(await wait {
                    panel.call(
                        "org.kde.StatusNotifierWatcher",
                        "/StatusNotifierWatcher",
                        "org.freedesktop.DBus.Properties",
                        "Get",
                        [
                            DBusValue.string("org.kde.StatusNotifierWatcher"),
                            DBusValue.string("RegisteredStatusNotifierItems"),
                        ]
                    )?.contains(name) == true
                })
            }
            GTKThread.sync { item.remove() }
            #expect(await wait { !panel.hasOwner(name) })
        }

        @Test func shortcutsTakeDBusMenusNames() {
            let quit = GTKMenuItem.Shortcut(KeyboardShortcut("q"))
            #expect(GTKStatusItem.keys(of: quit) == ["Control", "q"])
            let redo = GTKMenuItem.Shortcut(KeyboardShortcut("z", modifiers: [.command, .shift, .option]))
            #expect(GTKStatusItem.keys(of: redo) == ["Control", "Alt", "Shift", "z"])
            let delete = GTKMenuItem.Shortcut(KeyboardShortcut(.delete, modifiers: []))
            #expect(GTKStatusItem.keys(of: delete) == ["Delete"])
        }

        // MARK: Support

        /// The identifiers of the menu's items by label, in the layout as GLib prints it.
        private static func ids(in layout: String) -> [String: Int32] {
            var ids: [String: Int32] = [:]
            let pattern = /\((\d+), \{[^}]*'label': <'([^']*)'>/
            for match in layout.matches(of: pattern) {
                ids[String(match.2)] = Int32(match.1)
            }
            return ids
        }

        /// The revision of a layout, as GLib prints it.
        private static func revision(of layout: String) -> UInt32 {
            let match = layout.firstMatch(of: /^\((\d+),/)
            return match.flatMap { UInt32($0.1) } ?? 0
        }

        /// The bytes of a PNG image of RGBA pixels, not premultiplied, made by GDK.
        private static func png(width: Int, height: Int, rgba: [UInt8]) -> Data? {
            GTKThread.sync {
                let bytes = rgba.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
                defer { g_bytes_unref(bytes) }
                guard let texture = gdk_memory_texture_new(
                    Int32(width),
                    Int32(height),
                    GDK_MEMORY_R8G8B8A8,
                    bytes,
                    gsize(width * 4)
                ),
                      let png = gdk_texture_save_to_png_bytes(texture) else {
                    return nil
                }
                defer {
                    g_bytes_unref(png)
                    g_object_unref(UnsafeMutableRawPointer(texture))
                }
                var size: gsize = 0
                guard let data = g_bytes_get_data(png, &size) else {
                    return nil
                }
                return Data(bytes: data, count: Int(size))
            }
        }
    }
}
