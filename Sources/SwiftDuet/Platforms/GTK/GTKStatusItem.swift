import CGTK
import Foundation

// MARK: - GTKStatusItem

/// A Linux desktop panel status item and its menu, created and used exclusively on ``GTKThread``.
///
/// GTK 4 has no built-in tray icon API, so this class implements `StatusNotifierItem` over GDBus alongside a
/// `com.canonical.dbusmenu` menu. The desktop panel draws both the icon and menu itself, invoking `Activate` on primary
/// click and `ContextMenu` on secondary click when there is no menu. Those callbacks and menu activations are converted
/// into ``Event`` values and sent to the main actor.
///
/// Each item creates its own session D-Bus connection, claims `org.kde.StatusNotifierItem-<pid>-<count>`, and exports
/// `/StatusNotifierItem` and `/MenuBar`. It registers with `StatusNotifierWatcher` once both the bus name and watcher
/// exist, and re-registers whenever a new watcher appears (for example after a panel restart). Closing the connection
/// and releasing the bus name signals to the watcher that the item has been removed.
///
/// In a Flatpak, the item is known by the unique name that the bus gave its connection instead: the sandbox doesn't let
/// the application claim another, and the process's number, always a small one there, would be the same in several
/// applications.
final class GTKStatusItem: @unchecked Sendable {
    /// User interaction events forwarded from the desktop panel or menu.
    enum Event: Sendable {
        /// Primary click on the status icon.
        case activated
        /// Secondary click on the status icon when no menu is attached for the panel to open.
        case contextMenuRequested
        /// A menu item was clicked.
        case menuItemChosen(MenuItemID)
    }

    /// Snapshot of the item's visual state provided by the main actor.
    struct Content: Sendable, Equatable {
        /// Icon name in the current desktop icon theme, or `nil` if none.
        var themeName: String?
        /// Fallback PNG image data used when the panel theme lacks the named icon, or `nil`.
        var png: Data?
        /// Tooltip text displayed on hover, or `nil`.
        var toolTip: String?
        /// Top-level menu items, or `nil` when there is no menu.
        var menu: [GTKMenuItem]?
        /// Whether primary clicks call the item's `didClick()` instead of opening the menu.
        var takesClicks = false
    }

    /// Icon image formatted for StatusNotifierItem: unpremultiplied ARGB32 pixels in network byte order.
    private struct Pixmap: Equatable {
        var width: Int32
        var height: Int32
        var argb: Data
    }

    /// A menu node along with the identifiers of its submenu children.
    private struct MenuNode {
        /// Underlying menu item, or `nil` for the root node (`0`).
        var item: GTKMenuItem?
        /// Identifiers of child items in display order.
        var children: [Int32]
    }

    /// D-Bus object path for the status item interface.
    private static let itemPath = "/StatusNotifierItem"
    /// D-Bus object path for the exported menu interface.
    fileprivate static let menuPath = "/MenuBar"
    /// Sentinel object path indicating the absence of a menu, recognised by KDE and GNOME's AppIndicator extension.
    private static let noMenuPath = "/NO_DBUSMENU"
    private static let itemInterface = "org.kde.StatusNotifierItem"
    private static let menuInterface = "com.canonical.dbusmenu"
    /// Bus name and object path of the StatusNotifierWatcher service.
    private static let watcherName = "org.kde.StatusNotifierWatcher"
    private static let watcherPath = "/StatusNotifierWatcher"
    /// Starting ID for separator items (which have no caller-assigned IDs), placed above normal item IDs.
    private static let firstSeparatorID: Int32 = 0x10000

    /// Monotonic counter used to construct unique D-Bus names within the process.
    private nonisolated(unsafe) static var createdCount = 0
    /// Most recent XDG activation token supplied via `ProvideXdgActivationToken`, consumed when showing a window.
    private nonisolated(unsafe) static var activationToken: String?

    /// Dedicated D-Bus session connection owned by this status item.
    private let connection: OpaquePointer
    /// D-Bus name by which the watcher knows this item: one that it claims, or its connection's own.
    let busName: String
    /// Callback used to forward panel and menu events to the main actor.
    private let send: @Sendable (Event) -> Void
    /// Receiver bridging GDBus C callbacks back to `self`.
    private lazy var receiver = SignalReceiver(self)
    /// Object registration handles to unregister upon removal.
    private var registrations: [guint] = []
    /// Handle for the claimed D-Bus name, `0` when the item uses its connection's own, and watcher name watch.
    private var nameOwnership: guint = 0
    private var watcherWatch: guint = 0
    /// Whether this item currently has its D-Bus name.
    private var ownsName = false
    /// Whether a `StatusNotifierWatcher` is currently present on the bus.
    private var hasWatcher = false
    /// Whether ``remove()`` has been called.
    private(set) var isRemoved = false
    /// Currently displayed content.
    private var content = Content()
    /// Decoded ARGB pixmap for the current PNG icon, if any.
    private var pixmap: Pixmap?
    /// Monotonically incremented menu layout revision advertised to panels.
    private var menuRevision: UInt32 = 1
    /// Menu nodes keyed by ID, seeded with the root node at ID `0`.
    private var menuNodes: [Int32: MenuNode] = [0: MenuNode(children: [])]

    /// Creates a status item, exports it on D-Bus for the panel once registered, and sends interaction events via
    /// `send`.
    ///
    /// - Parameters:
    ///   - content: What the item shows.
    ///   - claimsName: Whether the item claims a D-Bus name, rather than use its connection's own.
    ///   - send: Callback that takes the events to the main actor.
    /// - Returns: `nil` if no D-Bus session bus is available.
    init?(_ content: Content, claimsName: Bool = !Sandbox.isFlatpak, send: @escaping @Sendable (Event) -> Void) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a status item must be created on GTK's thread")
        guard let connection = Self.makeConnection() else {
            return nil
        }
        self.connection = connection
        if claimsName {
            Self.createdCount += 1
            busName = "org.kde.StatusNotifierItem-\(getpid())-\(Self.createdCount)"
        }
        else {
            // A connection to a message bus always has a unique name.
            busName = String(cString: g_dbus_connection_get_unique_name(connection))
            ownsName = true
        }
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
        if claimsName {
            nameOwnership = g_bus_own_name_on_connection(
                connection,
                busName,
                CGTKBusNameOwnerNone,
                handleNameAcquired,
                handleNameLost,
                receiver.retainedData(),
                releaseSignalReceiver
            )
        }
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

    /// Opens a private D-Bus connection to the session bus, or returns `nil` if unavailable.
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
        // Closing this dedicated connection when removing the item must not terminate the app.
        g_dbus_connection_set_exit_on_close(connection, 0)
        return connection
    }

    // MARK: Availability

    /// Whether the session includes a desktop panel displaying StatusNotifierItems (a `StatusNotifierWatcher` on the
    /// session bus reporting a registered host, or any watcher that omits the property).
    ///
    /// GNOME requires the AppIndicator extension for a watcher to exist; KDE, Xfce, Cinnamon, MATE, and most Wayland
    /// panels provide one out of the box.
    static var isAvailable: Bool {
        guard let connection = DBus.sessionBus,
              let hasOwner = DBus.callBus(
                  connection,
                  "NameHasOwner",
                  DBusValue.tuple([DBusValue.string(watcherName)])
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
            interface: DBus.propertiesInterface,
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

    /// Returns and clears the activation token sent by the panel for the most recent icon click, so the window shown in
    /// response can receive focus on Wayland.
    static func takeActivationToken() -> String? {
        activationToken.take()
    }

    // MARK: Changes

    /// Updates the displayed icon, tooltip, or menu and emits D-Bus signals for any changed properties.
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
        // StatusNotifierItem defines no dedicated signal for ItemIsMenu or Menu changes; emit NewStatus so panels that
        // re-read all properties on any signal (such as KDE and Xfce) pick them up.
        if status != before.status || changed.contains("ItemIsMenu") || changed.contains("Menu") {
            changed.append("Status")
            emitItemSignal("NewStatus", DBusValue.tuple([DBusValue.string(status)]))
        }
        if !changed.isEmpty {
            DBus.emit(
                connection,
                path: Self.itemPath,
                interface: DBus.propertiesInterface,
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

    /// Applies `content` locally without emitting D-Bus signals. Unreadable PNG data logs a warning and preserves the
    /// existing icon.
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

    /// Unregisters the item from the panel, releases its D-Bus name, and drops its connection reference so GLib closes
    /// it once pending dispatches finish. Safe to call repeatedly.
    ///
    /// The connection is not force-closed synchronously because `g_bus_own_name` and `g_bus_watch_name` send initial
    /// messages asynchronously; closing immediately triggers GLib critical warnings.
    func remove() {
        guard !isRemoved else {
            return
        }
        isRemoved = true
        g_bus_unwatch_name(watcherWatch)
        if nameOwnership != 0 {
            g_bus_unown_name(nameOwnership)
        }
        for registration in registrations {
            g_dbus_connection_unregister_object(connection, registration)
        }
        registrations = []
        g_object_unref(UnsafeMutableRawPointer(connection))
    }

    /// Emits a signal on the `org.kde.StatusNotifierItem` interface.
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

    /// Called when the item acquires its D-Bus name.
    fileprivate func nameAcquired() {
        ownsName = true
        registerWithWatcher()
    }

    /// Called if the item loses its D-Bus name or the connection closes.
    fileprivate func nameLost() {
        ownsName = false
        if !isRemoved {
            SDLogger.swiftDuet.warning("A status item lost its D-Bus name, \(busName), and isn't shown")
        }
    }

    /// Called when `StatusNotifierWatcher` appears on the session bus.
    fileprivate func watcherAppeared() {
        hasWatcher = true
        registerWithWatcher()
    }

    /// Called when `StatusNotifierWatcher` disappears; registration will retry when a new watcher appears.
    fileprivate func watcherVanished() {
        hasWatcher = false
    }

    /// Registers the status item with the watcher once both the bus name and watcher are present.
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

    /// `Active` when an icon is set, or `Passive` when hidden due to having no icon.
    private var status: String {
        content.themeName?.isEmpty == false || pixmap != nil ? "Active" : "Passive"
    }

    /// Accessible title reported to screen readers: the tooltip if present, otherwise the application name.
    private var title: String {
        content.toolTip ?? PlatformApplication.name
    }

    /// Whether panels should open the menu on primary click (when a menu is set and the item doesn't take clicks).
    private var itemIsMenu: Bool {
        content.menu != nil && !content.takesClicks
    }

    /// Exported menu object path, or the sentinel path when no menu exists.
    private var menuObjectPath: String {
        content.menu == nil ? Self.noMenuPath : Self.menuPath
    }

    /// Returns the requested `StatusNotifierItem` D-Bus property value, or `nil` if unknown.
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

    /// Handles a StatusNotifierItem D-Bus method call from the panel and returns the response variant, or `nil` for an
    /// empty response.
    ///
    /// - Throws: ``DBusMethodError`` if the method name is unknown.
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

    /// Encodes an optional pixmap as a D-Bus `a(iiay)` variant.
    private static func pixmaps(_ pixmap: Pixmap?) -> OpaquePointer {
        DBusValue.array(of: "(iiay)", pixmap.map { pixmap in
            [DBusValue.tuple([
                DBusValue.int32(pixmap.width),
                DBusValue.int32(pixmap.height),
                DBusValue.bytes(pixmap.argb),
            ])]
        } ?? [])
    }

    /// Decodes a PNG image into an ARGB8888 pixmap, or returns `nil` if the data is not a readable PNG.
    private static func pixmap(fromPNG png: Data) -> Pixmap? {
        guard let texture = GTKWindow.texture(fromPNG: png) else {
            return nil
        }
        defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
        guard let downloader = gdk_texture_downloader_new(texture) else {
            return nil
        }
        defer { gdk_texture_downloader_free(downloader) }
        // Unpremultiplied 8-bit alpha, red, green, blue bytes in order.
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

    /// Assigns menu node identifiers, reusing item IDs for commands/submenus and sequential IDs from
    /// ``firstSeparatorID`` for separators.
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

    /// Returns the requested D-Bus menu property value, or `nil` if no property matches `name`.
    fileprivate func menuProperty(_ name: String) -> OpaquePointer? {
        switch name {
        case "Version": DBusValue.uint32(3)
        case "TextDirection": DBusValue.string("ltr")
        case "Status": DBusValue.string("normal")
        case "IconThemePath": DBusValue.strings([])
        default: nil
        }
    }

    /// Encodes a menu node's properties in `com.canonical.dbusmenu` format, omitting properties with default values.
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

    /// Returns the `com.canonical.dbusmenu` modifier and key names for `shortcut` (such as `["Control", "q"]`), or
    /// `nil` if GDK has no name for the key.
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

    /// Encodes the `(ia{sv}av)` menu layout for `id` and its descendants up to `depth` levels (or all levels when
    /// `depth` is negative).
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

    /// Encodes the `(ia{sv})` property tuple for a menu item.
    private func groupProperties(of id: Int32, node: MenuNode) -> OpaquePointer {
        DBusValue.tuple([DBusValue.int32(id), DBusValue.dictionary(Self.properties(of: node))])
    }

    /// Dispatches a panel menu event (invoking the item if `eventID` is `"clicked"`).
    ///
    /// - Returns: Whether the menu contains an item with `id`.
    private func handleMenuEvent(id: Int32, eventID: String) -> Bool {
        guard let node = menuNodes[id] else {
            return false
        }
        if eventID == "clicked", let item = node.item, case .command = item.kind, item.isEnabled {
            send(.menuItemChosen(item.id))
        }
        return true
    }

    /// Handles a `com.canonical.dbusmenu` D-Bus method call and returns the response variant, or `nil` for an empty
    /// response.
    ///
    /// Requested property name filters are ignored; all properties are returned, as permitted by the specification.
    ///
    /// - Throws: ``DBusMethodError`` if the method, item, or property is unknown.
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

    /// Dispatches an incoming D-Bus method call for either the item or menu interface.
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

    /// Introspection XML describing the `org.kde.StatusNotifierItem` D-Bus interface.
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

    /// Introspection XML describing the `com.canonical.dbusmenu` D-Bus interface.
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

/// D-Bus error returned when a status item or menu method invocation cannot be fulfilled.
private enum DBusMethodError: Error {
    case unknownMethod
    case unknownItem(Int32)
    case unknownProperty(String)

    /// The D-Bus error name.
    var name: String {
        switch self {
        case .unknownMethod: "org.freedesktop.DBus.Error.UnknownMethod"
        case .unknownItem, .unknownProperty: "org.freedesktop.DBus.Error.InvalidArgs"
        }
    }

    /// The D-Bus error message.
    var message: String {
        switch self {
        case .unknownMethod: "No such method"
        case let .unknownItem(id): "No menu item \(id)"
        case let .unknownProperty(name): "No property \(name)"
        }
    }
}

// MARK: - Handlers

/// `GDBusInterfaceMethodCallFunc` callback for the status item and menu D-Bus objects.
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

/// `GDBusInterfaceGetPropertyFunc` callback for the status item and menu D-Bus objects.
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
    return String(cString: path) == GTKStatusItem.menuPath ? item.menuProperty(name) : item.itemProperty(name)
}

/// `GBusNameAcquiredCallback` invoked when the status item claims its D-Bus name.
private func handleNameAcquired(_ connection: OpaquePointer?, _ name: UnsafePointer<gchar>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.nameAcquired()
}

/// `GBusNameLostCallback` invoked if the status item loses its D-Bus name.
private func handleNameLost(_ connection: OpaquePointer?, _ name: UnsafePointer<gchar>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.nameLost()
}

/// `GBusNameAppearedCallback` invoked when the StatusNotifierWatcher appears on D-Bus.
private func handleWatcherAppeared(
    _ connection: OpaquePointer?,
    _ name: UnsafePointer<gchar>?,
    _ owner: UnsafePointer<gchar>?,
    _ data: gpointer?
) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.watcherAppeared()
}

/// `GBusNameVanishedCallback` invoked when the StatusNotifierWatcher leaves the bus.
private func handleWatcherVanished(_ connection: OpaquePointer?, _ name: UnsafePointer<gchar>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKStatusItem.self)?.watcherVanished()
}

/// `GAsyncReadyCallback` for watcher registration; logs failures unless the item has since been removed.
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
