import CGTK
import Foundation

// MARK: - GTKStatusItem

/// An icon in the panel of a Linux desktop, with its menu, on ``GTKThread``, where it's created and used only.
///
/// GTK 4 has no tray icon, so the item is a StatusNotifierItem, which the desktop's panel shows, with its menu exported
/// through `com.canonical.dbusmenu`, both written with GDBus. The panel draws the icon and the menu itself, and calls
/// the item's methods when the user clicks: `Activate` for the primary button, and `ContextMenu` for the secondary when
/// the item has no menu. The item turns those calls, and the choice of a menu's item, into ``Event``s, which it sends
/// to the main actor.
///
/// Each item has a connection of its own to the session bus, on which it owns the name
/// `org.kde.StatusNotifierItem-<process>-<number>` and exports its objects at the paths that the specification gives,
/// `/StatusNotifierItem` and `/MenuBar`. It registers the name with the `StatusNotifierWatcher` once both exist, and
/// again whenever a watcher appears, as when the panel restarts. Releasing the name, and the connection, is how the
/// watcher learns that the item is gone.
final class GTKStatusItem: @unchecked Sendable {
    /// What the user does with the icon or its menu.
    enum Event: Sendable {
        /// The icon was clicked with the primary button.
        case activated
        /// The icon was clicked with the secondary button, and the item has no menu for the panel to open.
        case contextMenuRequested
        /// An item of the menu was chosen.
        case menuItemChosen(MenuItemID)
    }

    /// What the item shows, as the main actor gives it.
    struct Content: Sendable, Equatable {
        /// The icon's name in the icon theme, or `nil` for none.
        var themeName: String?
        /// The bytes of a PNG image, which the panel shows when its theme has no icon of that name, or `nil` for none.
        var png: Data?
        /// The text shown when the pointer rests on the icon, or `nil` for none.
        var toolTip: String?
        /// The menu's items, or `nil` for no menu.
        var menu: [GTKMenuItem]?
        /// Whether a click shows a window, so that the panel gives the primary click to the item instead of the menu.
        var hasWindow = false
    }

    /// An image of the icon, as the StatusNotifierItem carries it: ARGB32 pixels, not premultiplied, in the network's
    /// byte order.
    private struct Pixmap: Equatable {
        var width: Int32
        var height: Int32
        var argb: Data
    }

    /// An item of the menu, with the identifiers of its items.
    private struct MenuNode {
        /// The item, or `nil` for the menu's root.
        var item: GTKMenuItem?
        /// The identifiers of the items of its submenu.
        var children: [Int32]
    }

    /// The path of the StatusNotifierItem.
    private static let itemPath = "/StatusNotifierItem"
    /// The path of the menu.
    private static let menuPath = "/MenuBar"
    /// The path that says the item has no menu, as KDE and GNOME's AppIndicator extension read it.
    private static let noMenuPath = "/NO_DBUSMENU"
    private static let itemInterface = "org.kde.StatusNotifierItem"
    private static let menuInterface = "com.canonical.dbusmenu"
    private static let propertiesInterface = "org.freedesktop.DBus.Properties"
    /// The watcher's bus name and interface.
    private static let watcherName = "org.kde.StatusNotifierWatcher"
    private static let watcherPath = "/StatusNotifierWatcher"
    /// The first identifier of the menu's separators, which have none of their own; above those of the other items.
    private static let firstSeparatorID: Int32 = 0x10000

    /// How many items the process created, which numbers their names.
    private nonisolated(unsafe) static var createdCount = 0
    /// The token that the panel gave last with `ProvideXdgActivationToken`, until a window takes it.
    private nonisolated(unsafe) static var activationToken: String?

    /// The item's own connection to the session bus.
    private let connection: OpaquePointer
    /// The bus name that the item owns.
    let busName: String
    /// Sends the item's events to the main actor.
    private let send: @Sendable (Event) -> Void
    /// Receives GDBus's calls.
    private lazy var receiver = SignalReceiver(self)
    /// The registrations of the item's objects.
    private var registrations: [guint] = []
    /// The ownership of the bus name, and the watch of the watcher's.
    private var nameOwnership: guint = 0
    private var watcherWatch: guint = 0
    /// Whether the item owns its bus name.
    private var ownsName = false
    /// Whether a `StatusNotifierWatcher` is on the bus.
    private var hasWatcher = false
    /// Whether the item was removed.
    private(set) var isRemoved = false
    /// What the item shows.
    private var content = Content()
    /// The icon's image, from the PNG image, or `nil` if there's none.
    private var pixmap: Pixmap?
    /// The revision of the menu's layout, which grows each time it changes.
    private var menuRevision: UInt32 = 1
    /// The menu's items by identifier, with its root, 0.
    private var menuNodes: [Int32: MenuNode] = [0: MenuNode(children: [])]

    /// Creates the item, which the panel shows once the watcher knows it, and sends its events with `send`.
    ///
    /// - Returns: `nil` if there's no session bus to export the item on.
    init?(_ content: Content, send: @escaping @Sendable (Event) -> Void) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a status item must be created on GTK's thread")
        guard let connection = Self.makeConnection() else {
            return nil
        }
        self.connection = connection
        Self.createdCount += 1
        busName = "org.kde.StatusNotifierItem-\(getpid())-\(Self.createdCount)"
        self.send = send
        apply(content)

        var vtable = GDBusInterfaceVTable()
        vtable.method_call = handleMethodCall
        vtable.get_property = handleGetProperty
        for (path, interface) in [(Self.itemPath, Self.itemInterfaceInfo), (Self.menuPath, Self.menuInterfaceInfo)] {
            var error: UnsafeMutablePointer<GError>?
            let registration = g_dbus_connection_register_object(
                connection,
                path,
                interface,
                &vtable,
                receiver.retainedData(),
                releaseSignalReceiver,
                &error
            )
            if registration == 0 {
                SDLogger.swiftDuet.warning(
                    "A status item's \(path) couldn't be exported on D-Bus: \(takeMessage(of: error) ?? "")"
                )
            }
            else {
                registrations.append(registration)
            }
        }
        nameOwnership = g_bus_own_name_on_connection(
            connection,
            busName,
            CGTKBusNameOwnerNone,
            handleNameAcquired,
            handleNameLost,
            receiver.retainedData(),
            releaseSignalReceiver
        )
        watcherWatch = g_bus_watch_name_on_connection(
            connection,
            Self.watcherName,
            CGTKBusNameWatcherNone,
            handleWatcherAppeared,
            handleWatcherVanished,
            receiver.retainedData(),
            releaseSignalReceiver
        )
    }

    /// A connection of the item's own to the session bus, or `nil` if there's no session bus.
    private static func makeConnection() -> OpaquePointer? {
        var error: UnsafeMutablePointer<GError>?
        guard let address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, nil, &error) else {
            SDLogger.swiftDuet.warning("The session's D-Bus can't be found: \(takeMessage(of: error) ?? "")")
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
            SDLogger.swiftDuet.warning("The session's D-Bus can't be reached: \(takeMessage(of: error) ?? "")")
            return nil
        }
        // Closing it, as removing the item does, mustn't end the process.
        g_dbus_connection_set_exit_on_close(connection, 0)
        return connection
    }

    // MARK: Availability

    /// Whether the session has a panel that shows StatusNotifierItems: a `StatusNotifierWatcher` on the session bus,
    /// which says that a host is registered. A watcher that doesn't say counts as one that has a host.
    ///
    /// GNOME has no watcher unless the AppIndicator extension is enabled; KDE, Xfce, Cinnamon, MATE and most panels of
    /// Wayland's compositors have one.
    static var isAvailable: Bool {
        guard let connection = DBus.sessionBus,
              let hasOwner = DBus.callAndWait(
                  connection,
                  destination: "org.freedesktop.DBus",
                  path: "/org/freedesktop/DBus",
                  interface: "org.freedesktop.DBus",
                  method: "NameHasOwner",
                  parameters: DBusValue.tuple([DBusValue.string(watcherName)])
              ) else {
            return false
        }
        defer { g_variant_unref(hasOwner) }
        guard DBusValue.child(of: hasOwner, at: 0, { g_variant_get_boolean($0) != 0 }) else {
            return false
        }
        guard let answer = DBus.callAndWait(
            connection,
            destination: watcherName,
            path: watcherPath,
            interface: propertiesInterface,
            method: "Get",
            parameters: DBusValue.tuple([
                DBusValue.string(watcherName),
                DBusValue.string("IsStatusNotifierHostRegistered"),
            ])
        ) else {
            return true
        }
        defer { g_variant_unref(answer) }
        return DBusValue.child(of: answer, at: 0) { variant in
            guard let value = g_variant_get_variant(variant) else {
                return true
            }
            defer { g_variant_unref(value) }
            return g_variant_classify(value) != G_VARIANT_CLASS_BOOLEAN || g_variant_get_boolean(value) != 0
        }
    }

    /// Takes the activation token that the panel gave for the last click on an icon, if it gave one, so that a window
    /// that the click shows can have the focus on Wayland.
    static func takeActivationToken() -> String? {
        defer { activationToken = nil }
        return activationToken
    }

    // MARK: Changes

    /// Changes what the item shows, and tells the panel what changed.
    func update(_ content: Content) {
        guard !isRemoved else {
            return
        }
        let before = (
            status: status,
            title: title,
            itemIsMenu: itemIsMenu,
            menuObjectPath: menuObjectPath,
            pixmap: pixmap,
            themeName: self.content.themeName,
            menu: self.content.menu
        )
        apply(content)
        var changed: [String] = []
        if content.themeName != before.themeName || pixmap != before.pixmap {
            changed += ["IconName", "IconPixmap"]
            emitItemSignal("NewIcon")
        }
        if title != before.title {
            changed += ["Title", "ToolTip"]
            emitItemSignal("NewTitle")
            emitItemSignal("NewToolTip")
        }
        if itemIsMenu != before.itemIsMenu {
            changed.append("ItemIsMenu")
        }
        if menuObjectPath != before.menuObjectPath {
            changed.append("Menu")
        }
        // The specification has no signal for ItemIsMenu and Menu, so NewStatus is emitted for them too: the panels
        // that read every property again on any of its signals, such as KDE's and Xfce's, read them then.
        if status != before.status || changed.contains("ItemIsMenu") || changed.contains("Menu") {
            changed.append("Status")
            emitItemSignal("NewStatus", DBusValue.tuple([DBusValue.string(status)]))
        }
        if !changed.isEmpty {
            DBus.emit(
                connection,
                path: Self.itemPath,
                interface: Self.propertiesInterface,
                signal: "PropertiesChanged",
                parameters: DBusValue.tuple([
                    DBusValue.string(Self.itemInterface),
                    DBusValue.dictionary(changed.compactMap { name in itemProperty(name).map { (name, $0) } }),
                    DBusValue.strings([]),
                ])
            )
        }
        if content.menu != before.menu {
            menuRevision &+= 1
            DBus.emit(
                connection,
                path: Self.menuPath,
                interface: Self.menuInterface,
                signal: "LayoutUpdated",
                parameters: DBusValue.tuple([DBusValue.uint32(menuRevision), DBusValue.int32(0)])
            )
        }
    }

    /// Takes the content, with its image and its menu, without telling the panel. Bytes that aren't a PNG image are
    /// reported, and the icon keeps the image it had.
    private func apply(_ content: Content) {
        if content.png != self.content.png {
            if let png = content.png {
                if let pixmap = Self.pixmap(fromPNG: png) {
                    self.pixmap = pixmap
                }
                else {
                    SDLogger.swiftDuet.warning(
                        "A status item's icon isn't a PNG image that can be read, so the item keeps the image it had"
                    )
                }
            }
            else {
                pixmap = nil
            }
        }
        if content.menu != self.content.menu {
            makeMenuNodes(content.menu ?? [])
        }
        self.content = content
    }

    /// Takes the item from the panel: releases its bus name, and its connection, which closes once GLib has finished
    /// with it. It does nothing afterwards.
    ///
    /// The connection isn't closed at once: watching a name and owning one send their first messages a moment after
    /// they begin, which GLib reports as critical errors if the connection is closed by then.
    func remove() {
        guard !isRemoved else {
            return
        }
        isRemoved = true
        g_bus_unwatch_name(watcherWatch)
        g_bus_unown_name(nameOwnership)
        for registration in registrations {
            g_dbus_connection_unregister_object(connection, registration)
        }
        registrations = []
        g_object_unref(UnsafeMutableRawPointer(connection))
    }

    /// Emits a signal of the StatusNotifierItem.
    private func emitItemSignal(_ signal: String, _ parameters: OpaquePointer? = nil) {
        DBus.emit(
            connection,
            path: Self.itemPath,
            interface: Self.itemInterface,
            signal: signal,
            parameters: parameters
        )
    }

    // MARK: Watcher

    /// The item owns its bus name.
    fileprivate func nameAcquired() {
        ownsName = true
        registerWithWatcher()
    }

    /// The item lost its bus name, which another program took, or the connection closed.
    fileprivate func nameLost() {
        ownsName = false
        if !isRemoved {
            SDLogger.swiftDuet.warning("A status item lost its D-Bus name, \(busName), and isn't shown")
        }
    }

    /// A watcher appeared on the bus, or was there when the item began watching.
    fileprivate func watcherAppeared() {
        hasWatcher = true
        registerWithWatcher()
    }

    /// The watcher left the bus; the item registers again with the next one.
    fileprivate func watcherVanished() {
        hasWatcher = false
    }

    /// Registers the item with the watcher, if both its name and the watcher exist.
    private func registerWithWatcher() {
        guard ownsName, hasWatcher, !isRemoved else {
            return
        }
        g_dbus_connection_call(
            connection,
            Self.watcherName,
            Self.watcherPath,
            Self.watcherName,
            "RegisterStatusNotifierItem",
            DBusValue.tuple([DBusValue.string(busName)]),
            nil,
            CGTKDBusCallNoAutoStart,
            -1,
            nil,
            handleRegistration,
            receiver.retainedData()
        )
    }

    // MARK: StatusNotifierItem

    /// `Active`, or `Passive` while the icon has no image, which the panels hide.
    private var status: String {
        content.themeName?.isEmpty == false || pixmap != nil ? "Active" : "Passive"
    }

    /// The item's name, which panels read to screen readers: the tool tip, or else the application's name.
    private var title: String {
        content.toolTip ?? PlatformApplication.name
    }

    /// Whether the panel opens the menu with the primary click too: when there's a menu and no window.
    private var itemIsMenu: Bool {
        content.menu != nil && !content.hasWindow
    }

    /// The path of the menu, or the one that says there's none.
    private var menuObjectPath: String {
        content.menu == nil ? Self.noMenuPath : Self.menuPath
    }

    /// The value of one of the StatusNotifierItem's properties, or `nil` if it has none of that name.
    fileprivate func itemProperty(_ name: String) -> OpaquePointer? {
        switch name {
        case "Category": DBusValue.string("ApplicationStatus")
        case "Id": DBusValue.string(PlatformApplication.name)
        case "Title": DBusValue.string(title)
        case "Status": DBusValue.string(status)
        case "WindowId": DBusValue.int32(0)
        case "IconName": DBusValue.string(content.themeName ?? "")
        case "IconPixmap": Self.pixmaps(pixmap)
        case "IconThemePath", "OverlayIconName", "AttentionIconName", "AttentionMovieName": DBusValue.string("")
        case "OverlayIconPixmap", "AttentionIconPixmap": Self.pixmaps(nil)
        case "ToolTip":
            DBusValue.tuple([
                DBusValue.string(""),
                Self.pixmaps(nil),
                DBusValue.string(content.toolTip ?? ""),
                DBusValue.string(""),
            ])
        case "ItemIsMenu": DBusValue.bool(itemIsMenu)
        case "Menu": DBusValue.objectPath(menuObjectPath)
        default: nil
        }
    }

    /// Does what the panel asked of the StatusNotifierItem, and returns the answer, or `nil` for an empty one.
    ///
    /// - Throws: ``DBusMethodError`` for a method the item doesn't have.
    private func callItemMethod(
        _ method: String,
        _ parameters: OpaquePointer
    ) throws(DBusMethodError) -> OpaquePointer? {
        switch method {
        case "Activate":
            send(.activated)
        case "ContextMenu":
            send(.contextMenuRequested)
        case "SecondaryActivate", "Scroll":
            break
        case "ProvideXdgActivationToken":
            Self.activationToken = DBusValue.string(in: parameters, at: 0)
        default:
            throw .unknownMethod
        }
        return nil
    }

    /// The `a(iiay)` of an image, or of none.
    private static func pixmaps(_ pixmap: Pixmap?) -> OpaquePointer {
        DBusValue.array(of: "(iiay)", pixmap.map { pixmap in
            [DBusValue.tuple([
                DBusValue.int32(pixmap.width),
                DBusValue.int32(pixmap.height),
                DBusValue.bytes(pixmap.argb),
            ])]
        } ?? [])
    }

    /// The image of a PNG image's bytes, or `nil` if they aren't a PNG image that can be read.
    private static func pixmap(fromPNG png: Data) -> Pixmap? {
        guard let texture = GTKWindow.texture(fromPNG: png) else {
            return nil
        }
        defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
        guard let downloader = gdk_texture_downloader_new(texture) else {
            return nil
        }
        defer { gdk_texture_downloader_free(downloader) }
        // Alpha, red, green and blue, a byte each, in that order, without premultiplying.
        gdk_texture_downloader_set_format(downloader, GDK_MEMORY_A8R8G8B8)
        var stride: gsize = 0
        guard let bytes = gdk_texture_downloader_download_bytes(downloader, &stride) else {
            return nil
        }
        defer { g_bytes_unref(bytes) }
        let width = Int(gdk_texture_get_width(texture))
        let height = Int(gdk_texture_get_height(texture))
        var size: gsize = 0
        guard let pixels = g_bytes_get_data(bytes, &size), Int(size) >= Int(stride) * (height - 1) + width * 4 else {
            return nil
        }
        var argb = Data(capacity: width * height * 4)
        for row in 0 ..< height {
            argb.append(pixels.advanced(by: row * Int(stride)).assumingMemoryBound(to: UInt8.self), count: width * 4)
        }
        return Pixmap(width: Int32(width), height: Int32(height), argb: argb)
    }

    // MARK: Menu

    /// Gives the menu's items their identifiers: their own, and from ``firstSeparatorID`` for the separators.
    private func makeMenuNodes(_ items: [GTKMenuItem]) {
        var nodes: [Int32: MenuNode] = [:]
        var nextSeparatorID = Self.firstSeparatorID
        func add(_ items: [GTKMenuItem]) -> [Int32] {
            items.map { item in
                let id: Int32
                var children: [Int32] = []
                switch item.kind {
                case .separator:
                    id = nextSeparatorID
                    nextSeparatorID += 1
                case let .submenu(items):
                    id = Int32(item.id)
                    children = add(items)
                case .command:
                    id = Int32(item.id)
                }
                nodes[id] = MenuNode(item: item, children: children)
                return id
            }
        }
        nodes[0] = MenuNode(children: add(items))
        menuNodes = nodes
    }

    /// The value of one of the menu's properties, or `nil` if it has none of that name.
    fileprivate func menuProperty(_ name: String) -> OpaquePointer? {
        switch name {
        case "Version": DBusValue.uint32(3)
        case "TextDirection": DBusValue.string("ltr")
        case "Status": DBusValue.string("normal")
        case "IconThemePath": DBusValue.strings([])
        default: nil
        }
    }

    /// The properties of an item of the menu, as `com.canonical.dbusmenu` names them, leaving out those that have their
    /// default values.
    private static func properties(of node: MenuNode) -> [(String, OpaquePointer)] {
        guard let item = node.item else {
            return [("children-display", DBusValue.string("submenu"))]
        }
        var properties: [(String, OpaquePointer)] = []
        switch item.kind {
        case .separator:
            return [("type", DBusValue.string("separator"))]
        case .submenu:
            properties.append(("children-display", DBusValue.string("submenu")))
        case .command:
            if let isChecked = item.isChecked {
                properties.append(("toggle-type", DBusValue.string("checkmark")))
                properties.append(("toggle-state", DBusValue.int32(isChecked ? 1 : 0)))
            }
            if let shortcut = item.shortcut, let keys = keys(of: shortcut) {
                properties.append(("shortcut", DBusValue.array(of: "as", [DBusValue.strings(keys)])))
            }
        }
        properties.append(("label", DBusValue.string(item.title)))
        if !item.isEnabled {
            properties.append(("enabled", DBusValue.bool(false)))
        }
        return properties
    }

    /// The names of a shortcut's modifiers and key, as `com.canonical.dbusmenu` writes them, such as
    /// `["Control", "q"]`, or `nil` if GDK has no name for the key.
    static func keys(of shortcut: GTKMenuItem.Shortcut) -> [String]? {
        guard let name = gdk_keyval_name(shortcut.keyval) else {
            return nil
        }
        let modifiers: [(GdkModifierType, String)] = [
            (GDK_CONTROL_MASK, "Control"),
            (GDK_ALT_MASK, "Alt"),
            (GDK_SHIFT_MASK, "Shift"),
            (GDK_SUPER_MASK, "Super"),
        ]
        return modifiers.filter { shortcut.modifiers & $0.0.rawValue != 0 }.map(\.1) + [String(cString: name)]
    }

    /// The layout of an item of the menu and of its items, `(ia{sv}av)`, down to `depth` levels, or every level for a
    /// negative depth.
    private func layout(of id: Int32, node: MenuNode, depth: Int32) -> OpaquePointer {
        let children = depth == 0 ? [] : node.children.compactMap { child in
            menuNodes[child].map { DBusValue.variant(layout(of: child, node: $0, depth: depth - 1)) }
        }
        return DBusValue.tuple([
            DBusValue.int32(id),
            DBusValue.dictionary(Self.properties(of: node)),
            DBusValue.array(of: "v", children),
        ])
    }

    /// The `(ia{sv})` of an item of the menu.
    private func groupProperties(of id: Int32, node: MenuNode) -> OpaquePointer {
        DBusValue.tuple([DBusValue.int32(id), DBusValue.dictionary(Self.properties(of: node))])
    }

    /// Does what an event of the panel's on an item of the menu asks: a click chooses it.
    ///
    /// - Returns: Whether the menu has the item.
    private func handleMenuEvent(id: Int32, eventID: String) -> Bool {
        guard let node = menuNodes[id] else {
            return false
        }
        if eventID == "clicked", let item = node.item, case .command = item.kind, item.isEnabled {
            send(.menuItemChosen(item.id))
        }
        return true
    }

    /// Does what the panel asked of the menu, and returns the answer, or `nil` for an empty one.
    ///
    /// The names of the properties that the panel asks for are ignored: every property is given, which the
    /// specification allows.
    ///
    /// - Throws: ``DBusMethodError`` for a method the menu doesn't have, or an item it doesn't have.
    private func callMenuMethod(
        _ method: String,
        _ parameters: OpaquePointer
    ) throws(DBusMethodError) -> OpaquePointer? {
        switch method {
        case "GetLayout":
            let parentID = DBusValue.int32(in: parameters, at: 0)
            guard let node = menuNodes[parentID] else {
                throw .unknownItem(parentID)
            }
            let depth = DBusValue.int32(in: parameters, at: 1)
            return DBusValue.tuple([DBusValue.uint32(menuRevision), layout(of: parentID, node: node, depth: depth)])
        case "GetGroupProperties":
            var ids = DBusValue.int32s(in: parameters, at: 0)
            if ids.isEmpty {
                ids = menuNodes.keys.sorted()
            }
            let found = ids.compactMap { id in menuNodes[id].map { groupProperties(of: id, node: $0) } }
            return DBusValue.tuple([DBusValue.array(of: "(ia{sv})", found)])
        case "GetProperty":
            let id = DBusValue.int32(in: parameters, at: 0)
            let name = DBusValue.string(in: parameters, at: 1)
            guard let node = menuNodes[id] else {
                throw .unknownItem(id)
            }
            // The values are floating: the one asked for goes into the answer, and the others are freed.
            var value: OpaquePointer?
            for (property, made) in Self.properties(of: node) {
                if property == name, value == nil {
                    value = made
                }
                else {
                    g_variant_unref(g_variant_ref_sink(made))
                }
            }
            guard let value else {
                throw .unknownProperty(name)
            }
            return DBusValue.tuple([DBusValue.variant(value)])
        case "Event":
            let id = DBusValue.int32(in: parameters, at: 0)
            guard handleMenuEvent(id: id, eventID: DBusValue.string(in: parameters, at: 1)) else {
                throw .unknownItem(id)
            }
            return nil
        case "EventGroup":
            var missing: [Int32] = []
            DBusValue.child(of: parameters, at: 0) { events in
                for index in 0 ..< DBusValue.count(of: events) {
                    DBusValue.child(of: events, at: index) { event in
                        let id = DBusValue.int32(in: event, at: 0)
                        if !handleMenuEvent(id: id, eventID: DBusValue.string(in: event, at: 1)) {
                            missing.append(id)
                        }
                    }
                }
            }
            return DBusValue.tuple([DBusValue.array(of: "i", missing.map(DBusValue.int32))])
        case "AboutToShow":
            return DBusValue.tuple([DBusValue.bool(false)])
        case "AboutToShowGroup":
            let missing = DBusValue.int32s(in: parameters, at: 0).filter { menuNodes[$0] == nil }
            return DBusValue.tuple([
                DBusValue.array(of: "i", []),
                DBusValue.array(of: "i", missing.map(DBusValue.int32)),
            ])
        default:
            throw .unknownMethod
        }
    }

    // MARK: D-Bus

    /// Answers a call of a method of one of the item's objects.
    fileprivate func call(
        _ method: String,
        path: String,
        parameters: OpaquePointer,
        invocation: OpaquePointer
    ) {
        do {
            let answer = path == Self.menuPath
                ? try callMenuMethod(method, parameters)
                : try callItemMethod(method, parameters)
            g_dbus_method_invocation_return_value(invocation, answer)
        }
        catch {
            g_dbus_method_invocation_return_dbus_error(invocation, error.name, error.message)
        }
    }

    /// The description of the StatusNotifierItem's interface.
    fileprivate nonisolated(unsafe) static let itemInterfaceInfo = DBus.interface(itemInterface, in: """
    <node>
      <interface name="org.kde.StatusNotifierItem">
        <property name="Category" type="s" access="read"/>
        <property name="Id" type="s" access="read"/>
        <property name="Title" type="s" access="read"/>
        <property name="Status" type="s" access="read"/>
        <property name="WindowId" type="i" access="read"/>
        <property name="IconThemePath" type="s" access="read"/>
        <property name="IconName" type="s" access="read"/>
        <property name="IconPixmap" type="a(iiay)" access="read"/>
        <property name="OverlayIconName" type="s" access="read"/>
        <property name="OverlayIconPixmap" type="a(iiay)" access="read"/>
        <property name="AttentionIconName" type="s" access="read"/>
        <property name="AttentionIconPixmap" type="a(iiay)" access="read"/>
        <property name="AttentionMovieName" type="s" access="read"/>
        <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
        <property name="ItemIsMenu" type="b" access="read"/>
        <property name="Menu" type="o" access="read"/>
        <method name="ContextMenu">
          <arg name="x" type="i" direction="in"/>
          <arg name="y" type="i" direction="in"/>
        </method>
        <method name="Activate">
          <arg name="x" type="i" direction="in"/>
          <arg name="y" type="i" direction="in"/>
        </method>
        <method name="SecondaryActivate">
          <arg name="x" type="i" direction="in"/>
          <arg name="y" type="i" direction="in"/>
        </method>
        <method name="Scroll">
          <arg name="delta" type="i" direction="in"/>
          <arg name="orientation" type="s" direction="in"/>
        </method>
        <method name="ProvideXdgActivationToken">
          <arg name="token" type="s" direction="in"/>
        </method>
        <signal name="NewTitle"/>
        <signal name="NewIcon"/>
        <signal name="NewAttentionIcon"/>
        <signal name="NewOverlayIcon"/>
        <signal name="NewToolTip"/>
        <signal name="NewStatus">
          <arg name="status" type="s"/>
        </signal>
      </interface>
    </node>
    """)

    /// The description of the menu's interface.
    fileprivate nonisolated(unsafe) static let menuInterfaceInfo = DBus.interface(menuInterface, in: """
    <node>
      <interface name="com.canonical.dbusmenu">
        <property name="Version" type="u" access="read"/>
        <property name="TextDirection" type="s" access="read"/>
        <property name="Status" type="s" access="read"/>
        <property name="IconThemePath" type="as" access="read"/>
        <method name="GetLayout">
          <arg name="parentId" type="i" direction="in"/>
          <arg name="recursionDepth" type="i" direction="in"/>
          <arg name="propertyNames" type="as" direction="in"/>
          <arg name="revision" type="u" direction="out"/>
          <arg name="layout" type="(ia{sv}av)" direction="out"/>
        </method>
        <method name="GetGroupProperties">
          <arg name="ids" type="ai" direction="in"/>
          <arg name="propertyNames" type="as" direction="in"/>
          <arg name="properties" type="a(ia{sv})" direction="out"/>
        </method>
        <method name="GetProperty">
          <arg name="id" type="i" direction="in"/>
          <arg name="name" type="s" direction="in"/>
          <arg name="value" type="v" direction="out"/>
        </method>
        <method name="Event">
          <arg name="id" type="i" direction="in"/>
          <arg name="eventId" type="s" direction="in"/>
          <arg name="data" type="v" direction="in"/>
          <arg name="timestamp" type="u" direction="in"/>
        </method>
        <method name="EventGroup">
          <arg name="events" type="a(isvu)" direction="in"/>
          <arg name="idErrors" type="ai" direction="out"/>
        </method>
        <method name="AboutToShow">
          <arg name="id" type="i" direction="in"/>
          <arg name="needUpdate" type="b" direction="out"/>
        </method>
        <method name="AboutToShowGroup">
          <arg name="ids" type="ai" direction="in"/>
          <arg name="updatesNeeded" type="ai" direction="out"/>
          <arg name="idErrors" type="ai" direction="out"/>
        </method>
        <signal name="ItemsPropertiesUpdated">
          <arg name="updatedProps" type="a(ia{sv})"/>
          <arg name="removedProps" type="a(ias)"/>
        </signal>
        <signal name="LayoutUpdated">
          <arg name="revision" type="u"/>
          <arg name="parent" type="i"/>
        </signal>
        <signal name="ItemActivationRequested">
          <arg name="id" type="i"/>
          <arg name="timestamp" type="u"/>
        </signal>
      </interface>
    </node>
    """)
}

// MARK: - DBusMethodError

/// Why a method of the item's objects couldn't answer, as a D-Bus error.
private enum DBusMethodError: Error {
    case unknownMethod
    case unknownItem(Int32)
    case unknownProperty(String)

    /// The D-Bus error's name.
    var name: String {
        switch self {
        case .unknownMethod: "org.freedesktop.DBus.Error.UnknownMethod"
        case .unknownItem, .unknownProperty: "org.freedesktop.DBus.Error.InvalidArgs"
        }
    }

    /// The D-Bus error's message.
    var message: String {
        switch self {
        case .unknownMethod: "No such method"
        case let .unknownItem(id): "No menu item \(id)"
        case let .unknownProperty(name): "No property \(name)"
        }
    }
}

// MARK: - Handlers

/// The `GDBusInterfaceMethodCallFunc` of the item's objects.
private func handleMethodCall(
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
    guard let item = SignalReceiver.object(from: data, as: GTKStatusItem.self), let method, let path,
          let parameters else {
        g_dbus_method_invocation_return_dbus_error(invocation, "org.freedesktop.DBus.Error.UnknownObject", "Removed")
        return
    }
    item.call(String(cString: method), path: String(cString: path), parameters: parameters, invocation: invocation)
}

/// The `GDBusInterfaceGetPropertyFunc` of the item's objects.
private func handleGetProperty(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ property: UnsafePointer<gchar>?,
    _ error: UnsafeMutablePointer<UnsafeMutablePointer<GError>?>?,
    _ data: gpointer?
) -> OpaquePointer? {
    guard let item = SignalReceiver.object(from: data, as: GTKStatusItem.self), let path, let property else {
        return nil
    }
    let name = String(cString: property)
    return String(cString: path) == "/MenuBar" ? item.menuProperty(name) : item.itemProperty(name)
}

/// The `GBusNameAcquiredCallback` of the item's bus name.
private func handleNameAcquired(_ connection: OpaquePointer?, _ name: UnsafePointer<gchar>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.nameAcquired()
}

/// The `GBusNameLostCallback` of the item's bus name.
private func handleNameLost(_ connection: OpaquePointer?, _ name: UnsafePointer<gchar>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.nameLost()
}

/// The `GBusNameAppearedCallback` of the watcher's bus name.
private func handleWatcherAppeared(
    _ connection: OpaquePointer?,
    _ name: UnsafePointer<gchar>?,
    _ owner: UnsafePointer<gchar>?,
    _ data: gpointer?
) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.watcherAppeared()
}

/// The `GBusNameVanishedCallback` of the watcher's bus name.
private func handleWatcherVanished(_ connection: OpaquePointer?, _ name: UnsafePointer<gchar>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.watcherVanished()
}

/// The `GAsyncReadyCallback` of the registration with the watcher, which logs why it failed, unless the item was
/// removed meanwhile.
private func handleRegistration(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    let item = SignalReceiver.object(from: data, as: GTKStatusItem.self)
    releaseSignalReceiver(data)
    guard let source else {
        return
    }
    var error: UnsafeMutablePointer<GError>?
    if let answer = g_dbus_connection_call_finish(OpaquePointer(source), result, &error) {
        g_variant_unref(answer)
    }
    else if let message = takeMessage(of: error), let item, !item.isRemoved {
        SDLogger.swiftDuet.warning("The panel refused a status item: \(message)")
    }
}
