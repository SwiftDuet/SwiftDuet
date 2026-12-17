import CGTK
import Foundation

// MARK: - GTKWindow

/// A GTK window that shows a webview, on ``GTKThread``, where it's created and used only.
///
/// It turns GTK's signals into ``Event``s, which it sends to the main actor. GTK 4 doesn't let applications know or
/// choose where their windows are, so the window has no position.
final class GTKWindow: @unchecked Sendable {
    /// What happens to the window.
    enum Event: Sendable {
        /// The user asked to close the window, which stays open.
        case closeRequested
        /// The content area has a new size.
        case resized(Size)
        case minimized
        case maximized
        /// The window is neither minimised nor maximised any more.
        case restored
        case focused
        case unfocused
        /// The mouse entered or left the content area.
        case mouseEntered
        case mouseLeft
        /// The user chose an item of the menu bar, or pressed its shortcut.
        case menuItemChosen(MenuItemID)
    }

    /// What a window is like when it's created.
    struct Options: Sendable {
        var title = ""
        var contentSize = Size(width: 800, height: 600)
        /// The smallest size of the content area, or `nil` for none.
        var minimumContentSize: Size?
        /// The window that GTK keeps this one above, or `nil` for none.
        var transientFor: GTKWindow?
        /// Whether the window is transient for the window activated last among those that aren't, instead.
        var followsActiveWindow = false
        /// Whether the user can resize the window.
        var isResizable = true
        /// Whether the user can close the window.
        var isDeletable = true
        /// Whether the window has a frame with a title bar.
        var isDecorated = true
        /// Whether the window draws its background.
        var isOpaque = true
        /// The bytes of a PNG image that is the window's icon, or `nil` for the system's.
        var pngIcon: Data?
    }

    /// Where the window is and how large, as far as GTK says.
    struct Geometry: Sendable {
        /// The size of the content area.
        var contentSize: Size
        /// What the window adds to its content area: GTK's title bar, when GTK draws it.
        var decorationSize: Size
        /// The area of the window's monitor, or of the first one while the window isn't on a monitor.
        var screenArea: Rect
    }

    /// Whether the window is minimised, maximised or neither, to report only changes.
    private enum DisplayState {
        case normal
        case minimized
        case maximized
    }

    /// GTK's window, a `GtkApplicationWindow`, to which the object keeps a reference until it's destroyed.
    let window: UnsafeMutablePointer<GtkWindow>
    /// The webview, which fills the window.
    let content: UnsafeMutablePointer<GtkWidget>
    /// Holds the menu bar, when the window shows one, above the webview.
    private let column: UnsafeMutablePointer<GtkWidget>
    /// Holds the column, the hosts of the application's overlays above it, and a modal dialog above them while one is
    /// shown.
    let overlay: UnsafeMutablePointer<GtkWidget>
    /// The application's overlays above the page, from the bottom up.
    private(set) var overlays: [GTKOverlayHost] = []
    /// The layer of the modal dialog shown over the column, or `nil` if there's none.
    private var dialogLayer: UnsafeMutablePointer<GtkWidget>?
    /// The menu bar shown, or `nil` if there's none.
    private(set) var menuBar: UnsafeMutablePointer<GtkWidget>?
    /// The actions of the menu bar's items, or `nil` if there are none.
    private var actions: UnsafeMutablePointer<GSimpleActionGroup>?
    /// The shortcuts that reach the menu before the page, or `nil` if there are none.
    private var shortcuts: OpaquePointer?
    /// The window's surface, which exists from the start, because the window is realised at once.
    private let surface: OpaquePointer
    /// The surface's frame clock, which paints the window's frames.
    private let frameClock: OpaquePointer
    /// Follows the mouse over the content area.
    private let motion: OpaquePointer
    /// Sees the presses of the mouse's buttons on the content area, before the page.
    private let presses: OpaquePointer
    /// The press of the primary button that hasn't been released, or `nil` if there's none.
    private var press: OpaquePointer?
    /// Whether the user can close the window.
    private let isDeletable: Bool
    /// Sends the window's events to the main actor.
    private let send: @Sendable (Event) -> Void
    /// Receives GTK's signals.
    private lazy var signals = SignalReceiver(self)
    /// The last display state reported.
    private var displayState = DisplayState.normal
    /// The last size reported.
    private var reportedSize: Size
    /// The size last asked for, until GTK lays the window out with it.
    private var requestedSize: Size?
    /// How many times the requested size was given to GTK while the window was on the screen.
    private var resizeAttempts = 0
    /// Whether a check of the requested size is scheduled, so that sizes asked for one after the other share one chain
    /// of checks instead of each starting its own.
    private var isResizeCheckScheduled = false
    /// Whether GTK laid the window out since it was last shown.
    private var isLaidOutSinceShown = false
    /// Whether the requested size is asked for until the window has it or the attempts run out, whatever size GTK lays
    /// the window out with meanwhile.
    private var insistsOnRequestedSize = false
    /// Whether the window was active when it was last reported.
    private var isActive = false
    /// Whether the mouse was reported in the content area, and not that it left.
    private var isMouseInside = false
    /// Whether the window was destroyed.
    private var isDestroyed = false
    /// Whether the window is transient for the window activated last among those that aren't.
    private let followsActiveWindow: Bool

    /// The windows that are transient for the window activated last, and that window, if it's still there.
    private nonisolated(unsafe) static var followers: [ObjectIdentifier: GTKWindow] = [:]
    private nonisolated(unsafe) weak static var lastActive: GTKWindow?
    /// The application's window that has the focus, or `nil` if none has.
    private nonisolated(unsafe) weak static var activeWindow: GTKWindow?

    /// Whether GDK's display is Wayland's, whose desktops give the focus only with a token from the user's action.
    static let isWayland: Bool = {
        let type = g_type_from_name("GdkWaylandDisplay")
        guard type != 0, let display = gdk_display_get_default() else {
            return false
        }
        return g_type_check_instance_is_a(gObject(UnsafeMutableRawPointer(display)), type) != 0
    }()

    /// Creates the hidden window, which shows `content`, and sends its events with `send`.
    init(_ options: Options, content: UnsafeMutablePointer<GtkWidget>, send: @escaping @Sendable (Event) -> Void) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a GTK window must be created on GTK's thread")
        self.content = content
        self.send = send
        reportedSize = options.contentSize
        guard let widget = gtk_application_window_new(GTKThread.application) else {
            preconditionFailure("SwiftDuet: could not create a window")
        }
        g_object_ref(widget)
        window = gObject(widget)
        isDeletable = options.isDeletable
        gtk_window_set_title(window, options.title)
        gtk_window_set_resizable(window, options.isResizable ? 1 : 0)
        gtk_window_set_deletable(window, options.isDeletable ? 1 : 0)
        gtk_window_set_decorated(window, options.isDecorated ? 1 : 0)
        if !options.isOpaque {
            Self.prepareTransparency()
            gtk_widget_add_css_class(widget, Self.transparentClass)
        }
        guard let column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0), let overlay = gtk_overlay_new() else {
            preconditionFailure("SwiftDuet: could not prepare a window")
        }
        self.column = column
        self.overlay = overlay
        gtk_widget_set_vexpand(content, 1)
        gtk_box_append(gObject(column), content)
        gtk_overlay_set_child(gOpaque(overlay), column)
        gtk_window_set_child(window, overlay)
        if let minimum = options.minimumContentSize {
            gtk_widget_set_size_request(content, Int32(minimum.width.rounded(.up)), Int32(minimum.height.rounded(.up)))
        }
        followsActiveWindow = options.transientFor == nil && options.followsActiveWindow
        if let parent = options.transientFor, !parent.isDestroyed {
            gtk_window_set_transient_for(window, parent.window)
        }
        else if followsActiveWindow, let parent = Self.lastActive {
            gtk_window_set_transient_for(window, parent.window)
        }
        // So that the surface, its frame clock and the title bar exist before the window is shown.
        gtk_widget_realize(widget)
        guard let surface = gtk_native_get_surface(gOpaque(widget)),
              let frameClock = gdk_surface_get_frame_clock(surface),
              let motion = gtk_event_controller_motion_new(),
              let presses = gtk_event_controller_legacy_new() else {
            preconditionFailure("SwiftDuet: could not prepare a window")
        }
        self.surface = surface
        self.frameClock = frameClock
        self.motion = motion
        self.presses = presses
        if let png = options.pngIcon {
            setIcon(png)
        }
        gtk_widget_add_controller(content, motion)
        gtk_event_controller_set_propagation_phase(presses, GTK_PHASE_CAPTURE)
        gtk_widget_add_controller(content, presses)
        setContentSize(options.contentSize)
        if followsActiveWindow {
            Self.followers[ObjectIdentifier(self)] = self
        }

        signals.connect(
            widget,
            "close-request",
            handleCloseRequest as @convention(c) (gpointer?, gpointer?) -> gboolean
        )
        let notified = handleStateChange as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
        signals.connect(widget, "notify::maximized", notified)
        signals.connect(widget, "notify::fullscreened", notified)
        signals.connect(widget, "notify::is-active", notified)
        signals.connect(UnsafeMutableRawPointer(surface), "notify::state", notified)
        signals.connect(
            UnsafeMutableRawPointer(frameClock),
            "after-paint",
            handlePaint as @convention(c) (gpointer?, gpointer?) -> Void
        )
        let controller = UnsafeMutableRawPointer(motion)
        signals.connect(
            controller,
            "enter",
            handleMouseEnter as @convention(c) (gpointer?, Double, Double, gpointer?) -> Void
        )
        signals.connect(controller, "leave", handleMouseLeave as @convention(c) (gpointer?, gpointer?) -> Void)
        signals.connect(
            UnsafeMutableRawPointer(presses),
            "event",
            handlePress as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> gboolean
        )
        signals.connect(
            overlay,
            "get-child-position",
            handleChildPosition as @convention(c) (
                gpointer?,
                UnsafeMutablePointer<GtkWidget>?,
                UnsafeMutablePointer<GdkRectangle>?,
                gpointer?
            ) -> gboolean
        )
    }

    /// GTK's window, as a widget.
    private var widget: UnsafeMutablePointer<GtkWidget> {
        gObject(window)
    }

    // MARK: Geometry

    /// Where the window is and how large.
    var geometry: Geometry {
        .init(
            contentSize: requestedSize ?? laidOutContentSize ?? reportedSize,
            decorationSize: decorationSize,
            screenArea: screenArea
        )
    }

    /// The webview's size, or `nil` before GTK has laid it out.
    private var laidOutContentSize: Size? {
        let width = gtk_widget_get_width(content)
        let height = gtk_widget_get_height(content)
        guard width > 0, height > 0 else {
            return nil
        }
        return Size(width: Double(width), height: Double(height))
    }

    /// What the window adds to its content area: GTK's title bar, when GTK draws it.
    private var decorationSize: Size {
        let width = gtk_widget_get_width(widget)
        let height = gtk_widget_get_height(widget)
        if width > 0, height > 0, let content = laidOutContentSize {
            return Size(width: max(0, Double(width) - content.width), height: max(0, Double(height) - content.height))
        }
        // Not laid out yet: the window's smallest height is its title bar's and its content's.
        var windowHeight: Int32 = 0
        var contentHeight: Int32 = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, &windowHeight, nil, nil, nil)
        gtk_widget_measure(content, GTK_ORIENTATION_VERTICAL, -1, &contentHeight, nil, nil, nil)
        return Size(width: 0, height: Double(max(0, windowHeight - contentHeight)))
    }

    /// The area of the window's monitor, or of the first monitor while the window isn't on one. GTK 4 doesn't say which
    /// part of it panels and docks take.
    private var screenArea: Rect {
        var area = GdkRectangle()
        if let monitor {
            gdk_monitor_get_geometry(monitor, &area)
        }
        return Rect(
            origin: Point(x: Double(area.x), y: Double(area.y)),
            size: Size(width: Double(area.width), height: Double(area.height))
        )
    }

    /// The monitor that the window is on, or else the display's first, or `nil` if the display has none.
    private var monitor: OpaquePointer? {
        guard let display = gtk_widget_get_display(widget) else {
            return nil
        }
        if gdk_surface_get_mapped(surface) != 0, let monitor = gdk_display_get_monitor_at_surface(display, surface) {
            return monitor
        }
        guard let monitors = gdk_display_get_monitors(display), g_list_model_get_n_items(monitors) > 0,
              let first = g_list_model_get_item(monitors, 0) else {
            return nil
        }
        // The display keeps its monitors.
        g_object_unref(first)
        return OpaquePointer(first)
    }

    // MARK: Changes

    /// Sets the title bar's text.
    func setTitle(_ title: String) {
        gtk_window_set_title(window, title)
    }

    /// Resizes the window's content area. GTK 4 resizes a window through its default size, which includes the title
    /// bar.
    ///
    /// GTK applies a new default size to a window on the screen only when it lays out its surface again, so the surface
    /// is presented again with the window's layout, as GTK does when the window's decorations change, which doesn't
    /// activate it. A size that the compositor sends meanwhile replaces the default size, so the size is asked for
    /// again until the window has it, every tenth of a second for two seconds at most: a maximised window, for one,
    /// keeps its size.
    func setContentSize(_ size: Size) {
        requestedSize = size
        resizeAttempts = 0
        applyRequestedSize()
    }

    /// Gives GTK the requested size, and checks a moment later that a window on the screen has it.
    private func applyRequestedSize() {
        guard let size = requestedSize, !isDestroyed else {
            return
        }
        let decoration = decorationSize
        gtk_window_set_default_size(
            window,
            Int32((size.width + decoration.width).rounded()),
            Int32((size.height + decoration.height).rounded())
        )
        gtk_widget_queue_resize(widget)
        guard gtk_widget_get_mapped(widget) != 0 else {
            return
        }
        if let layout = gdk_toplevel_layout_new() {
            gdk_toplevel_layout_set_resizable(layout, gtk_window_get_resizable(window))
            gdk_toplevel_layout_set_maximized(layout, gtk_window_is_maximized(window))
            gdk_toplevel_layout_set_fullscreen(layout, gtk_window_is_fullscreen(window), nil)
            gdk_toplevel_present(surface, layout)
            gdk_toplevel_layout_unref(layout)
        }
        resizeAttempts += 1
        guard !isResizeCheckScheduled else {
            return
        }
        isResizeCheckScheduled = true
        let box = CallbackBox<Void> { [weak self] in
            self?.isResizeCheckScheduled = false
            self?.checkRequestedSize()
        }
        g_timeout_add_once(100, handleResizeCheck, box.retainedData())
    }

    /// Asks for the requested size again if GTK hasn't laid the window out with it, or gives up after a few attempts.
    private func checkRequestedSize() {
        guard let requestedSize, laidOutContentSize != requestedSize else {
            return
        }
        if resizeAttempts < 20 {
            applyRequestedSize()
        }
        else {
            self.requestedSize = nil
            insistsOnRequestedSize = false
            // Reports the size that the window kept, which no frame may paint again.
            framePainted()
        }
    }

    /// Shows the window and makes it the active one, if the system allows it, even if it's minimised.
    func present() {
        gtk_window_present(window)
    }

    /// Shows a status item's window, with the activation token that the panel gave for the click on the icon, if it
    /// gave one, with which a desktop on Wayland gives the window the focus.
    func presentForStatusItem() {
        if let token = GTKStatusItem.takeActivationToken() {
            gtk_window_set_startup_id(window, token)
        }
        gtk_window_present(window)
    }

    /// Shows the window, even if it's minimised, and makes it the active one, if the system allows it.
    ///
    /// A desktop on Wayland gives the focus only with a token from a click or a key that the user pressed in the window
    /// that has it, and GNOME answers any other request, even between the application's own windows, by telling the
    /// user that the window is ready. So on Wayland a window on the screen isn't presented again; on X11, one that is
    /// already active, or on the screen while none of the application's windows has the focus, isn't either. The
    /// request would change nothing, or be refused, noisily, as macOS refuses it quietly.
    ///
    /// The exception is a window activated after a later instance of the application gave its token of activation, as
    /// it does when it's launched to open a URL: the window is presented with that token, which the desktop honours.
    func activate() {
        if let token = GTKInstanceChannel.takeActivationToken() {
            gtk_window_set_startup_id(window, token)
            gtk_window_unminimize(window)
            gtk_window_present(window)
            return
        }
        let isOnScreen = gtk_widget_get_visible(widget) != 0 && !isMinimized
        if isActive || (isOnScreen && (Self.isWayland || Self.activeWindow == nil)) {
            return
        }
        gtk_window_unminimize(window)
        gtk_window_present(window)
    }

    /// Whether the window's surface is minimised.
    private var isMinimized: Bool {
        gdk_toplevel_get_state(surface).rawValue & GDK_TOPLEVEL_STATE_MINIMIZED.rawValue != 0
    }

    /// Minimises the window. The desktop may refuse, and on Wayland GTK doesn't learn that it did.
    func minimize() {
        guard !isDestroyed else {
            return
        }
        gtk_window_minimize(window)
    }

    /// Maximises the window, bringing it back first if it's minimised, unless the user can't resize it.
    func maximize() {
        guard !isDestroyed, gtk_window_get_resizable(window) != 0 else {
            return
        }
        if isMinimized {
            gtk_window_unminimize(window)
        }
        gtk_window_maximize(window)
    }

    /// Brings back a minimised window as it was, or takes a window out of full screen, or gives a maximised window its
    /// earlier size.
    func restore() {
        guard !isDestroyed else {
            return
        }
        if isMinimized {
            gtk_window_unminimize(window)
        }
        else if gtk_window_is_fullscreen(window) != 0 {
            gtk_window_unfullscreen(window)
        }
        else if gtk_window_is_maximized(window) != 0 {
            gtk_window_unmaximize(window)
        }
    }

    /// Hides the window without destroying it.
    func hide() {
        gtk_widget_set_visible(widget, 0)
        isLaidOutSinceShown = false
        updateMouse(isInside: false)
    }

    /// Destroys the window. It does nothing afterwards.
    func destroy() {
        guard !isDestroyed else {
            return
        }
        isDestroyed = true
        Self.followers[ObjectIdentifier(self)] = nil
        if Self.lastActive === self {
            Self.lastActive = nil
        }
        if Self.activeWindow === self {
            Self.activeWindow = nil
        }
        signals.disconnect(from: widget)
        signals.disconnect(from: UnsafeMutableRawPointer(surface))
        signals.disconnect(from: UnsafeMutableRawPointer(frameClock))
        signals.disconnect(from: UnsafeMutableRawPointer(motion))
        signals.disconnect(from: UnsafeMutableRawPointer(presses))
        signals.disconnect(from: overlay)
        forgetPress()
        for host in overlays {
            removeOverlay(host)
        }
        // The window holds the group while it lives; this reference is the window's own. Freeing the group frees its
        // actions, which disconnects their handlers and releases what they hold.
        if let actions {
            signals.disconnect(from: UnsafeMutableRawPointer(actions))
            g_object_unref(UnsafeMutableRawPointer(actions))
            self.actions = nil
        }
        gtk_window_destroy(window)
        g_object_unref(window)
    }

    // MARK: Menu bar

    /// Replaces the window's menu bar, its actions and its shortcuts, and shows the bar if `showsBar` is `true`. A bar
    /// that comes or goes keeps the content area's size.
    func setMenuBar(_ items: [GTKMenuItem], showsBar: Bool) {
        guard !isDestroyed else {
            return
        }
        let contentSize = requestedSize ?? laidOutContentSize
        let hadBar = menuBar != nil
        if let menuBar {
            gtk_box_remove(gObject(column), menuBar)
            self.menuBar = nil
        }
        if let actions {
            signals.disconnect(from: UnsafeMutableRawPointer(actions))
            gtk_widget_insert_action_group(widget, Self.actionPrefix, nil)
            g_object_unref(UnsafeMutableRawPointer(actions))
            self.actions = nil
        }
        if let shortcuts {
            gtk_widget_remove_controller(widget, shortcuts)
            self.shortcuts = nil
        }
        if !items.isEmpty, let actions = g_simple_action_group_new(), let shortcuts = gtk_shortcut_controller_new() {
            self.actions = actions
            self.shortcuts = shortcuts
            gtk_event_controller_set_propagation_phase(shortcuts, GTK_PHASE_CAPTURE)
            let model = menu(of: items, actions: actions, shortcuts: shortcuts)
            gtk_widget_insert_action_group(widget, Self.actionPrefix, OpaquePointer(actions))
            gtk_widget_add_controller(widget, shortcuts)
            if showsBar, let bar = gtk_popover_menu_bar_new_from_model(model) {
                gtk_box_prepend(gObject(column), bar)
                menuBar = bar
            }
            g_object_unref(UnsafeMutableRawPointer(model))
        }
        if hadBar != (menuBar != nil), let contentSize {
            setContentSize(contentSize)
        }
        blockColumn(dialogLayer != nil)
    }

    /// The prefix of the actions of the menu bar's items.
    private static let actionPrefix = "swiftduet"

    /// The menu of `items`, whose separators divide it into sections, with an action for each item and a shortcut for
    /// each item whose shortcut reaches the menu before the page.
    private func menu(
        of items: [GTKMenuItem],
        actions: UnsafeMutablePointer<GSimpleActionGroup>,
        shortcuts: OpaquePointer
    ) -> UnsafeMutablePointer<GMenuModel> {
        let menu = g_menu_new()!
        var section = g_menu_new()!
        var isEmpty = true
        /// Adds the section to the menu, and starts another.
        func closeSection() {
            if !isEmpty {
                g_menu_append_section(menu, nil, gObject(UnsafeMutableRawPointer(section)))
            }
            g_object_unref(UnsafeMutableRawPointer(section))
            section = g_menu_new()!
            isEmpty = true
        }
        for item in items {
            switch item.kind {
            case .separator:
                closeSection()
            case let .submenu(children):
                let submenu = self.menu(of: children, actions: actions, shortcuts: shortcuts)
                if item.isEnabled {
                    g_menu_append_submenu(section, item.title, submenu)
                }
                else {
                    addDisabledSubmenu(item, submenu, to: section, actions: actions)
                }
                g_object_unref(UnsafeMutableRawPointer(submenu))
                isEmpty = false
            case .command:
                addCommand(item, to: section, actions: actions, shortcuts: shortcuts)
                isEmpty = false
            }
        }
        closeSection()
        g_object_unref(UnsafeMutableRawPointer(section))
        return gObject(UnsafeMutableRawPointer(menu))
    }

    /// Adds a submenu that is disabled to a section of a menu: GTK shows an item insensitive while its action is
    /// disabled, so the submenu's item has an action of its own that never is enabled. Its items are disabled too.
    private func addDisabledSubmenu(
        _ item: GTKMenuItem,
        _ submenu: UnsafeMutablePointer<GMenuModel>,
        to section: OpaquePointer,
        actions: UnsafeMutablePointer<GSimpleActionGroup>
    ) {
        guard let menuItem = g_menu_item_new_submenu(item.title, submenu) else {
            return
        }
        let name = "submenu\(item.id)"
        if let action = g_simple_action_new(name, nil) {
            g_simple_action_set_enabled(action, 0)
            g_action_map_add_action(OpaquePointer(actions), action)
            g_object_unref(UnsafeMutableRawPointer(action))
            g_menu_item_set_attribute_value(menuItem, "action", g_variant_new_string("\(Self.actionPrefix).\(name)"))
        }
        g_menu_append_item(section, menuItem)
        g_object_unref(UnsafeMutableRawPointer(menuItem))
    }

    /// Adds an item that does something to a section of a menu, with its action and its shortcut.
    private func addCommand(
        _ item: GTKMenuItem,
        to section: OpaquePointer,
        actions: UnsafeMutablePointer<GSimpleActionGroup>,
        shortcuts: OpaquePointer
    ) {
        let name = "item\(item.id)"
        let action = if let isChecked = item.isChecked {
            g_simple_action_new_stateful(name, nil, g_variant_new_boolean(isChecked ? 1 : 0))
        }
        else {
            g_simple_action_new(name, nil)
        }
        guard let action else {
            return
        }
        g_simple_action_set_enabled(action, item.isEnabled ? 1 : 0)
        signals.connect(
            UnsafeMutableRawPointer(action),
            "activate",
            handleMenuAction as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void
        )
        g_action_map_add_action(OpaquePointer(actions), action)
        g_object_unref(UnsafeMutableRawPointer(action))

        let detailedName = "\(Self.actionPrefix).\(name)"
        guard let menuItem = g_menu_item_new(item.title, detailedName) else {
            return
        }
        if let shortcut = item.shortcut {
            let modifiers = GdkModifierType(rawValue: shortcut.modifiers)
            if let accelerator = gtk_accelerator_name(shortcut.keyval, modifiers) {
                g_menu_item_set_attribute_value(menuItem, "accel", g_variant_new_string(accelerator))
                g_free(accelerator)
            }
            if item.interceptsShortcut, let trigger = gtk_keyval_trigger_new(shortcut.keyval, modifiers),
               let named = gtk_named_action_new(detailedName), let gtkShortcut = gtk_shortcut_new(trigger, named) {
                gtk_shortcut_controller_add_shortcut(shortcuts, gtkShortcut)
            }
        }
        g_menu_append_item(section, menuItem)
        g_object_unref(UnsafeMutableRawPointer(menuItem))
    }

    /// The user chose an item, or pressed its shortcut.
    fileprivate func menuActionActivated(_ action: OpaquePointer?) {
        guard let action, let name = g_action_get_name(action).map({ String(cString: $0) }),
              let id = MenuItemID(name.dropFirst("item".count)) else {
            return
        }
        send(.menuItemChosen(id))
    }

    // MARK: Modal dialogs

    /// Shows a modal dialog's layer over the menu bar and the content, which receive none of the user's clicks and keys
    /// until it's removed, after restoring the window if it's minimised. The menu bar's shortcuts don't work meanwhile.
    ///
    /// - Parameters:
    ///   - layer: The dialog's layer, which covers the window's content area.
    ///   - focus: The widget of the dialog that takes the keyboard.
    ///   - defaultWidget: The widget that the Return key activates in a field, such as the primary button.
    /// - Returns: Whether the layer is shown: `false` if the window was destroyed or already shows a dialog.
    func showDialog(
        _ layer: UnsafeMutablePointer<GtkWidget>,
        focus: UnsafeMutablePointer<GtkWidget>?,
        defaultWidget: UnsafeMutablePointer<GtkWidget>?
    ) -> Bool {
        guard !isDestroyed, dialogLayer == nil else {
            return false
        }
        dialogLayer = layer
        gtk_overlay_add_overlay(gOpaque(overlay), layer)
        blockColumn(true)
        for host in overlays {
            block(host, true)
        }
        gtk_window_set_default_widget(window, defaultWidget)
        // Unminimising presents the surface again, which a window on the screen doesn't need.
        if isMinimized {
            gtk_window_unminimize(window)
        }
        if let focus {
            gtk_widget_grab_focus(focus)
        }
        return true
    }

    /// Removes a modal dialog's layer, and gives the content back the user's clicks and keys, and the keyboard.
    func removeDialog(_ layer: UnsafeMutablePointer<GtkWidget>) {
        guard !isDestroyed, dialogLayer == layer else {
            return
        }
        dialogLayer = nil
        gtk_overlay_remove_overlay(gOpaque(overlay), layer)
        gtk_window_set_default_widget(window, nil)
        blockColumn(false)
        for host in overlays {
            block(host, false)
        }
        gtk_widget_grab_focus(content)
    }

    /// Whether the menu bar and the content receive the user's clicks and keys, as they do while no dialog is shown.
    var acceptsInput: Bool {
        gtk_widget_get_can_target(column) != 0 && gtk_widget_get_can_focus(column) != 0
            && shortcuts.map { gtk_event_controller_get_propagation_phase($0) != GTK_PHASE_NONE } ?? true
    }

    /// Keeps the user's clicks and keys from the menu bar and the content, and the menu bar's shortcuts from working,
    /// or lets them through again.
    private func blockColumn(_ isBlocked: Bool) {
        gtk_widget_set_can_target(column, isBlocked ? 0 : 1)
        gtk_widget_set_can_focus(column, isBlocked ? 0 : 1)
        if let menuBar {
            gtk_widget_set_sensitive(menuBar, isBlocked ? 0 : 1)
        }
        if let shortcuts {
            gtk_event_controller_set_propagation_phase(shortcuts, isBlocked ? GTK_PHASE_NONE : GTK_PHASE_CAPTURE)
        }
        gtk_window_set_handle_menubar_accel(window, isBlocked ? 0 : 1)
    }

    // MARK: Overlays

    /// Shows an overlay's host above the page and the overlays added before it, but below a modal dialog, after taking
    /// it away from the window that had it, or moves it to the top if it's one of this window's. The host is made and
    /// filled first, if it hasn't been.
    func addOverlay(_ host: GTKOverlayHost) {
        guard !isDestroyed, let widget = host.makeWidget() else {
            return
        }
        if let other = host.window, other !== self {
            other.removeOverlay(host)
        }
        if host.window === self {
            overlays.removeAll { $0 === host }
        }
        else {
            host.window = self
            gtk_overlay_add_overlay(gOpaque(overlay), widget)
        }
        overlays.append(host)
        // Children are drawn in order, and the dialog's layer, if there's one, stays the last.
        gtk_widget_insert_before(widget, overlay, dialogLayer)
        block(host, dialogLayer != nil)
        host.updateVisibility()
        gtk_widget_queue_allocate(overlay)
    }

    /// Takes an overlay's host away, keeping what is in it. If it had the keyboard, the page has it.
    func removeOverlay(_ host: GTKOverlayHost) {
        guard host.window === self else {
            return
        }
        let hadFocus = hasFocus(within: host)
        host.window = nil
        overlays.removeAll { $0 === host }
        if let widget = host.widget {
            block(host, false)
            gtk_overlay_remove_overlay(gOpaque(overlay), widget)
        }
        if hadFocus, !isDestroyed, dialogLayer == nil {
            gtk_widget_grab_focus(content)
        }
    }

    /// Lays out an overlay's host again, after its rectangle or whether it's hidden changed. If it had the keyboard and
    /// is no longer seen, the page has it.
    func overlayDidChange(_ host: GTKOverlayHost) {
        guard host.window === self, !isDestroyed else {
            return
        }
        let hadFocus = hasFocus(within: host)
        host.updateVisibility()
        gtk_widget_queue_allocate(overlay)
        if hadFocus, !host.isVisible, dialogLayer == nil {
            gtk_widget_grab_focus(content)
        }
    }

    /// Whether the keyboard's focus is on an overlay's host or a widget in it.
    private func hasFocus(within host: GTKOverlayHost) -> Bool {
        guard let widget = host.widget, let focus = gtk_window_get_focus(window) else {
            return false
        }
        return focus == widget || gtk_widget_is_ancestor(focus, widget) != 0
    }

    /// Keeps the user's clicks and keys from an overlay's host while a modal dialog is shown, or lets them through
    /// again.
    private func block(_ host: GTKOverlayHost, _ isBlocked: Bool) {
        if let widget = host.widget {
            gtk_widget_set_can_target(widget, isBlocked ? 0 : 1)
            gtk_widget_set_can_focus(widget, isBlocked ? 0 : 1)
        }
    }

    /// Where an overlay's host goes in the window's `GtkOverlay`, or `nil` for a child that isn't one, such as a modal
    /// dialog's layer, which GTK places itself.
    ///
    /// The host's rectangle is measured from the top-left corner of the webview, which the menu bar can push down, and
    /// rounded to whole points, no farther than ``farthestEdge``. GTK never makes a widget smaller than it needs, so
    /// the host is never smaller than what its widgets need.
    fileprivate func position(of child: UnsafeMutablePointer<GtkWidget>) -> GdkRectangle? {
        guard let host = overlays.first(where: { $0.widget == child }) else {
            return nil
        }
        var origin = graphene_point_t(x: 0, y: 0)
        var webViewOrigin = graphene_point_t(x: 0, y: 0)
        if gtk_widget_compute_point(content, overlay, &origin, &webViewOrigin) == 0 {
            webViewOrigin = graphene_point_t(x: 0, y: 0)
        }
        let frame = host.frame
        let left = Self.edge(Double(webViewOrigin.x) + frame.origin.x)
        let top = Self.edge(Double(webViewOrigin.y) + frame.origin.y)
        let right = Self.edge(Double(webViewOrigin.x) + frame.origin.x + frame.size.width)
        let bottom = Self.edge(Double(webViewOrigin.y) + frame.origin.y + frame.size.height)
        var minimumWidth: Int32 = 0
        var minimumHeight: Int32 = 0
        gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, &minimumWidth, nil, nil, nil)
        let width = max(right - left, minimumWidth)
        gtk_widget_measure(child, GTK_ORIENTATION_VERTICAL, width, &minimumHeight, nil, nil, nil)
        let height = max(bottom - top, minimumHeight)
        return GdkRectangle(x: left, y: top, width: width, height: height)
    }

    /// How far from the corner of the window's `GtkOverlay` an edge of an overlay's host can be, in points: far beyond
    /// any screen, and within what GTK's whole numbers hold.
    static let farthestEdge: Int32 = 1_000_000

    /// An edge of an overlay's host in whole points, no farther than ``farthestEdge``, since the rectangle comes from
    /// the application, which may have it from the page, and can have any number in it. One that isn't a number is 0.
    private static func edge(_ position: Double) -> Int32 {
        guard !position.isNaN else {
            return 0
        }
        let farthest = Double(farthestEdge)
        return .init(min(max(position.rounded(), -farthest), farthest))
    }

    // MARK: Icon

    /// Gives the desktop a PNG image as the window's icon, or logs why it can't.
    private func setIcon(_ png: Data) {
        guard let texture = Self.texture(fromPNG: png) else {
            SDLogger.swiftDuet.warning(
                "A window's icon isn't a PNG image that can be read, so the window keeps the system's"
            )
            return
        }
        let icons = g_list_append(nil, UnsafeMutableRawPointer(texture))
        gdk_toplevel_set_icon_list(surface, icons)
        g_list_free(icons)
        g_object_unref(UnsafeMutableRawPointer(texture))
    }

    /// The texture of GDK's that the bytes of a PNG image are, with a reference that the caller releases, or `nil` if
    /// they aren't a PNG image that can be read.
    static func texture(fromPNG png: Data) -> OpaquePointer? {
        guard png.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else {
            return nil
        }
        let bytes = png.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        var error: UnsafeMutablePointer<GError>?
        guard let texture = gdk_texture_new_from_bytes(bytes, &error) else {
            _ = takeMessage(of: error)
            return nil
        }
        return texture
    }

    // MARK: Transparency

    /// The CSS class of the windows that don't draw their background.
    private static let transparentClass = "swiftduet-transparent"

    /// Gives GTK the style of the windows that don't draw their background, the first time it's called.
    private static func prepareTransparency() {
        _ = isTransparencyPrepared
    }

    /// Whether GTK has the style of the windows that don't draw their background.
    private static let isTransparencyPrepared: Bool = {
        guard let display = gdk_display_get_default(), let provider = gtk_css_provider_new() else {
            return false
        }
        gtk_css_provider_load_from_string(provider, "window.\(transparentClass) { background: transparent; }")
        gtk_style_context_add_provider_for_display(
            display,
            OpaquePointer(provider),
            guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
        )
        return true
    }()

    // MARK: Drag regions

    /// Keeps the press of the primary button on the content area until it's released, so that a drag region can start a
    /// move from it. The page still receives the press.
    fileprivate func pressed(_ event: OpaquePointer) {
        switch gdk_event_get_event_type(event) {
        case GDK_BUTTON_PRESS where gdk_button_event_get_button(event) == 1:
            forgetPress()
            press = gdk_event_ref(event)
        case GDK_BUTTON_RELEASE where gdk_button_event_get_button(event) == 1:
            forgetPress()
        default:
            break
        }
    }

    /// Forgets the press of the primary button.
    private func forgetPress() {
        if let press {
            gdk_event_unref(press)
            self.press = nil
        }
    }

    /// The page pressed one of its drag regions: one click starts moving the window, and two do what the user's
    /// settings say that double-clicking a title bar does. Only a press of the primary button that hasn't been released
    /// counts, so a script can't move the window on its own.
    func pressTitleBar(clicks: Int) {
        guard let press, !isDestroyed else {
            return
        }
        switch clicks {
        case 1:
            var x = 0.0
            var y = 0.0
            gdk_event_get_position(press, &x, &y)
            gdk_toplevel_begin_move(surface, gdk_event_get_device(press), 1, x, y, gdk_event_get_time(press))
            // The compositor moves the window, and the release doesn't reach the page.
            forgetPress()
        case 2:
            doubleClickTitleBar(press)
        default:
            break
        }
    }

    /// Maximises or restores, minimises, lowers the window, shows its menu, or does nothing, as the user's settings say
    /// that double-clicking a title bar does.
    private func doubleClickTitleBar(_ press: OpaquePointer) {
        var value = GValue()
        g_value_init(&value, GType(16 << 2))
        defer { g_value_unset(&value) }
        if let settings = gtk_settings_get_default() {
            g_object_get_property(gObject(UnsafeMutableRawPointer(settings)), "gtk-titlebar-double-click", &value)
        }
        let action = g_value_get_string(&value).map { String(cString: $0) } ?? "toggle-maximize"
        switch action {
        case "toggle-maximize":
            guard gtk_window_get_resizable(window) != 0 else {
                return
            }
            if gtk_window_is_maximized(window) != 0 {
                gtk_window_unmaximize(window)
            }
            else {
                gtk_window_maximize(window)
            }
        case "minimize":
            gtk_window_minimize(window)
        case "lower":
            _ = gdk_toplevel_lower(surface)
        case "menu":
            _ = gdk_toplevel_show_window_menu(surface, press)
        default:
            break
        }
    }

    // MARK: Signals

    /// The user asked to close the window, which is ignored if the user can't close it.
    fileprivate func closeRequested() {
        if isDeletable {
            send(.closeRequested)
        }
    }

    /// Whether the window's size is its own, and not the screen's or the compositor's arrangement's: it isn't
    /// maximised, full screen or tiled.
    private var hasSizeOfItsOwn: Bool {
        let imposed = [
            GDK_TOPLEVEL_STATE_FULLSCREEN,
            GDK_TOPLEVEL_STATE_MAXIMIZED,
            GDK_TOPLEVEL_STATE_TILED,
            GDK_TOPLEVEL_STATE_TOP_TILED,
            GDK_TOPLEVEL_STATE_RIGHT_TILED,
            GDK_TOPLEVEL_STATE_BOTTOM_TILED,
            GDK_TOPLEVEL_STATE_LEFT_TILED,
        ].reduce(0) { $0 | $1.rawValue }
        return gdk_toplevel_get_state(surface).rawValue & imposed == 0
    }

    /// A frame was painted: reports the size of the content area if it changed.
    ///
    /// On X11, the server's answer to a size that GTK gave the window while it was hidden can arrive after a size asked
    /// for later, once the window is shown, and GTK then keeps the earlier size. So when the first layout since the
    /// window was shown doesn't have the requested size, it's asked for again until the window has it, as for a window
    /// on the screen.
    fileprivate func framePainted() {
        guard let size = laidOutContentSize else {
            return
        }
        if !isLaidOutSinceShown {
            isLaidOutSinceShown = true
            if let requestedSize, size != requestedSize, hasSizeOfItsOwn {
                insistsOnRequestedSize = true
                resizeAttempts = 0
                applyRequestedSize()
            }
        }
        if let requestedSize, size != requestedSize, insistsOnRequestedSize || size == reportedSize {
            // GTK hasn't laid the window out with the requested size yet.
            return
        }
        requestedSize = nil
        insistsOnRequestedSize = false
        if size != reportedSize {
            reportedSize = size
            send(.resized(size))
        }
    }

    /// Reports the changes of the window's state: active, minimised, maximised or full screen.
    fileprivate func stateChanged() {
        let isActive = gtk_window_is_active(window) != 0
        if isActive != self.isActive {
            self.isActive = isActive
            if isActive {
                Self.activeWindow = self
            }
            else if Self.activeWindow === self {
                Self.activeWindow = nil
            }
            if isActive, !followsActiveWindow {
                Self.lastActive = self
                for follower in Self.followers.values {
                    gtk_window_set_transient_for(follower.window, window)
                }
            }
            send(isActive ? .focused : .unfocused)
        }
        let state = gdk_toplevel_get_state(surface).rawValue
        let isMinimized = state & GDK_TOPLEVEL_STATE_MINIMIZED.rawValue != 0
        let isMaximized = gtk_window_is_maximized(window) != 0 || gtk_window_is_fullscreen(window) != 0
        let displayState: DisplayState = isMinimized ? .minimized : isMaximized ? .maximized : .normal
        guard displayState != self.displayState else {
            return
        }
        self.displayState = displayState
        switch displayState {
        case .minimized:
            updateMouse(isInside: false)
            send(.minimized)
        case .maximized:
            send(.maximized)
        case .normal:
            send(.restored)
        }
    }

    /// Reports whether the mouse is in the content area, if it changed.
    fileprivate func updateMouse(isInside: Bool) {
        guard isInside != isMouseInside else {
            return
        }
        isMouseInside = isInside
        send(isInside ? .mouseEntered : .mouseLeft)
    }
}

// MARK: - Signal handlers

/// `GtkWindow::close-request`: the window stays open, and its owner is asked.
private func handleCloseRequest(_ window: gpointer?, _ data: gpointer?) -> gboolean {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.closeRequested()
    return 1
}

/// `notify` of the window's `maximized`, `fullscreened` and `is-active`, and of its surface's `state`.
private func handleStateChange(_ object: gpointer?, _ property: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.stateChanged()
}

/// `GdkFrameClock::after-paint`.
private func handlePaint(_ clock: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.framePainted()
}

/// `GtkEventControllerMotion::enter`.
private func handleMouseEnter(_ controller: gpointer?, _ x: Double, _ y: Double, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.updateMouse(isInside: true)
}

/// The `GSourceOnceFunc` that checks that a window has the size asked for.
private func handleResizeCheck(_ data: gpointer?) {
    CallbackBox<Void>.call(data, with: ())
}

/// `GtkEventControllerLegacy::event`, before the page; the page still receives the event.
private func handlePress(_ controller: gpointer?, _ event: OpaquePointer?, _ data: gpointer?) -> gboolean {
    if let event {
        SignalReceiver.object(from: data, as: GTKWindow.self)?.pressed(event)
    }
    return 0
}

/// `GSimpleAction::activate`, of an item of the menu bar.
private func handleMenuAction(_ action: gpointer?, _ parameter: OpaquePointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.menuActionActivated(action.map(OpaquePointer.init))
}

/// Places an overlay's host in the window's `GtkOverlay`, and leaves the other children to GTK.
private func handleChildPosition(
    _ overlay: gpointer?,
    _ child: UnsafeMutablePointer<GtkWidget>?,
    _ allocation: UnsafeMutablePointer<GdkRectangle>?,
    _ data: gpointer?
) -> gboolean {
    guard let child, let allocation, let window = SignalReceiver.object(from: data, as: GTKWindow.self),
          let position = window.position(of: child) else {
        return 0
    }
    allocation.pointee = position
    return 1
}

/// `GtkEventControllerMotion::leave`.
private func handleMouseLeave(_ controller: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.updateMouse(isInside: false)
}
