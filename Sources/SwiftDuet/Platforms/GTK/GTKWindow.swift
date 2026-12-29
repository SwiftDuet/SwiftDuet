import CGTK
import Foundation

// MARK: - GTKWindow

/// A GTK window displaying a webview on ``GTKThread`` (where all access must occur).
///
/// Converts GTK signals into ``Event`` values dispatched to the main actor. Because GTK 4 does not expose or allow
/// setting absolute window positions, windows have no position property.
final class GTKWindow: @unchecked Sendable {
    /// Window lifecycle, state, input, and menu events emitted by GTK.
    enum Event: Sendable {
        /// User requested window closure (the window remains open).
        case closeRequested
        /// Content area resized to the given dimensions.
        case resized(Size)
        case minimized
        case maximized
        /// Window returned from minimised or maximised state to normal.
        case restored
        /// Window entered or left full screen.
        case fullScreenChanged(Bool)
        case focused
        case unfocused
        /// Pointer entered the content area.
        case mouseEntered
        case mouseLeft
        /// User activated a menu bar item or pressed its keyboard shortcut.
        case menuItemChosen(MenuItemID)
        /// User pressed the window's hotkey with the given number.
        case hotkeyPressed(MenuItemID)
        /// A drag that carries files moved over the page to the given point, in CSS pixels, or left it when `nil`.
        case fileDragMoved(Point?)
        /// Files or an image were dropped on the page at the given point, in CSS pixels.
        case dropped(Dropped, Point)
    }

    /// Initial configuration options for constructing a GTK window.
    struct Options: Sendable {
        var title = ""
        var contentSize = Size(width: 800, height: 600)
        /// Minimum allowed size of the content area, or `nil` for unconstrained.
        var minimumContentSize: Size?
        /// Parent window above which GTK keeps this window, or `nil` if independent.
        var transientFor: GTKWindow?
        /// Whether this window dynamically follows whichever non-follower window was last active.
        var followsActiveWindow = false
        /// Whether the window is user-resizable.
        var isResizable = true
        /// Whether the user can close the window.
        var isDeletable = true
        /// Whether the window displays a frame and title bar.
        var isDecorated = true
        /// Whether the window background is opaque.
        var isOpaque = true
        /// Colour of an opaque window's background, or `nil` for the theme's.
        var backgroundColor: Color?
        /// PNG image data for the window icon, or `nil` to use the system default.
        var pngIcon: Data?
        /// Whether the window takes drags that carry files or an image before WebKitGTK, to give them to Swift.
        var acceptsFileDrops = false
    }

    /// Window geometry reported by GTK.
    struct Geometry: Sendable {
        /// Size of the content area.
        var contentSize: Size
        /// Extra size added by window decorations (such as GTK's client-side title bar).
        var decorationSize: Size
        /// Bounds of the monitor containing the window (or the primary monitor while unmapped).
        var screenArea: Rect
    }

    /// Display state tracked to suppress duplicate transition events.
    private enum DisplayState {
        case normal
        case minimized
        case maximized
    }

    /// Underlying `GtkApplicationWindow` pointer, retained until destroyed.
    let window: UnsafeMutablePointer<GtkWindow>
    /// Embedded webview widget filling the content area.
    let content: UnsafeMutablePointer<GtkWidget>
    /// Vertical box holding the optional menu bar above the webview.
    private let column: UnsafeMutablePointer<GtkWidget>
    /// Root `GtkOverlay` containing the column, application overlay hosts, and any active modal dialog backdrop.
    let overlay: UnsafeMutablePointer<GtkWidget>
    /// Application overlay hosts stacked above the web page from bottom to top.
    private(set) var overlays: [GTKOverlayHost] = []
    /// Edges that resize the window, above everything else, or `nil` if its frame has them or the user can't resize it.
    private(set) var edges: GTKResizeEdges?
    /// Modal dialog backdrop overlay widget, or `nil` when no dialog is shown.
    private var dialogLayer: UnsafeMutablePointer<GtkWidget>?
    /// Menu bar widget currently displayed, or `nil` if none.
    private(set) var menuBar: UnsafeMutablePointer<GtkWidget>?
    /// Action group backing the active menu bar items, or `nil`.
    private var actions: UnsafeMutablePointer<GSimpleActionGroup>?
    /// Shortcut controller routing menu accelerators ahead of the web page, or `nil`.
    private var shortcuts: OpaquePointer?
    /// Action group of the window's hotkeys, or `nil`.
    private var hotkeyActions: UnsafeMutablePointer<GSimpleActionGroup>?
    /// Shortcut controller taking the window's hotkeys ahead of the web page, or `nil`.
    private var hotkeyShortcuts: OpaquePointer?
    /// Realised GDK surface for the window (allocated eagerly at creation).
    private let surface: OpaquePointer
    /// Frame clock driving paint callbacks on ``surface``.
    private let frameClock: OpaquePointer
    /// Motion controller tracking pointer entry and exit over the content area.
    private let motion: OpaquePointer
    /// Capture-phase event controller intercepting pointer presses before the web page.
    private let presses: OpaquePointer
    /// Active primary button press gesture sequence awaiting release, or `nil`.
    private var press: OpaquePointer?
    /// Whether the user can close the window.
    private let isDeletable: Bool
    /// Callback forwarding window events to the main actor.
    private let send: @Sendable (Event) -> Void
    /// GObject signal connection manager.
    private lazy var signals = SignalReceiver(self)
    /// Most recently emitted display state.
    private var displayState = DisplayState.normal
    /// Whether the window was last reported in full screen.
    private var isFullScreen = false
    /// Whether full screen was asked for last, which the compositor may not have answered yet.
    private var hasAskedForFullScreen = false
    /// Most recently emitted content size.
    private var reportedSize: Size
    /// Pending content size requested from Swift, cleared once GTK completes layout at that size.
    private var requestedSize: Size?
    /// Number of resize attempts applied for ``requestedSize`` while mapped.
    private var resizeAttempts = 0
    /// Whether a check of the requested size is scheduled, so that sizes asked for one after the other share one chain
    /// of checks instead of each starting its own.
    private var isResizeCheckScheduled = false
    /// Whether GTK laid the window out since it was last shown.
    private var isLaidOutSinceShown = false
    /// Whether to keep reapplying ``requestedSize`` across intermediate GTK layout passes until it sticks or attempts
    /// run out.
    private var insistsOnRequestedSize = false
    /// Most recently emitted active state.
    private var isActive = false
    /// Whether the pointer is currently reported as inside the content area.
    private var isMouseInside = false
    /// Whether the underlying `GtkWindow` has been destroyed.
    private var isDestroyed = false
    /// Whether this window automatically becomes transient for whichever non-follower window was last active.
    private let followsActiveWindow: Bool

    /// Windows tracking the active window and the most recently active non-follower window, if still alive.
    private nonisolated(unsafe) static var followers: [ObjectIdentifier: GTKWindow] = [:]
    private nonisolated(unsafe) weak static var lastActive: GTKWindow?
    /// Currently focused window owned by this application, or `nil`.
    private nonisolated(unsafe) weak static var activeWindow: GTKWindow?

    /// Whether the GDK display uses Wayland (where window activation requires a user-interaction token).
    static let isWayland: Bool = {
        let type = g_type_from_name("GdkWaylandDisplay")
        guard type != 0, let display = gdk_display_get_default() else {
            return false
        }
        return g_type_check_instance_is_a(gObject(UnsafeMutableRawPointer(display)), type) != 0
    }()

    /// Creates the hidden window containing `content` and forwards window events via `send`.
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
        else if let color = options.backgroundColor {
            gtk_widget_add_css_class(widget, Self.backgroundClass(of: color))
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
        // Realise the widget upfront so the GDK surface, frame clock, and title bar exist before showing.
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
        if options.acceptsFileDrops {
            takeFileDrops()
        }
        if options.isResizable, !options.isDecorated {
            edges = GTKResizeEdges(overlay: overlay, surface: surface)
        }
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

    /// The underlying `GtkWindow` cast to `GtkWidget`.
    private var widget: UnsafeMutablePointer<GtkWidget> {
        gObject(window)
    }

    /// Adds a drop target to the webview, in the capture phase, so that it takes drags that carry files or an image
    /// before WebKitGTK's own drop target, which is in the bubble phase: GTK propagates drag and drop events as it does
    /// the others. Other drags, which it doesn't accept, go on to WebKitGTK and the page.
    private func takeFileDrops() {
        guard let target = gtk_drop_target_async_new(nil, GDK_ACTION_COPY) else {
            SDLogger.swiftDuet.error("Could not prepare a window to take dropped files")
            return
        }
        gtk_event_controller_set_propagation_phase(target, GTK_PHASE_CAPTURE)
        gtk_widget_add_controller(content, target)
        let controller = UnsafeMutableRawPointer(target)
        signals.connect(
            controller,
            "accept",
            handleDropAccept as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> gboolean
        )
        let moved = handleFileDragMotion as @convention(c) (
            gpointer?,
            OpaquePointer?,
            Double,
            Double,
            gpointer?
        ) -> GdkDragAction
        signals.connect(controller, "drag-enter", moved)
        signals.connect(controller, "drag-motion", moved)
        signals.connect(
            controller,
            "drag-leave",
            handleFileDragLeave as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void
        )
        signals.connect(
            controller,
            "drop",
            handleFileDrop as @convention(c) (gpointer?, OpaquePointer?, Double, Double, gpointer?) -> gboolean
        )
    }

    /// Tells Swift where a drag that carries files is over the page, or that it left, when `point` is `nil`.
    fileprivate func fileDragMoved(to point: Point?) {
        send(.fileDragMoved(point))
    }

    /// Reads what was dropped on the page at `point`, files or else an image, and gives it to Swift, finishing `drop`
    /// once it has been read.
    ///
    /// - Returns: Whether the drop is being read, so that GTK waits for it to finish.
    fileprivate func receiveDrop(_ drop: OpaquePointer, at point: Point) -> Bool {
        guard let offer = DropOffer(drop) else {
            return false
        }
        DropReading(window: self, drop: drop, point: point, offer: offer).start()
        return true
    }

    /// Gives Swift what was dropped on the page at `point`.
    fileprivate func dropped(_ dropped: Dropped, at point: Point) {
        send(.dropped(dropped, point))
    }

    // MARK: Geometry

    /// Current content, decoration, and monitor geometry.
    var geometry: Geometry {
        .init(
            contentSize: requestedSize ?? laidOutContentSize ?? reportedSize,
            decorationSize: decorationSize,
            screenArea: screenArea
        )
    }

    /// Current laid-out webview size, or `nil` before GTK's first layout pass.
    private var laidOutContentSize: Size? {
        let width = gtk_widget_get_width(content)
        let height = gtk_widget_get_height(content)
        guard width > 0, height > 0 else {
            return nil
        }
        return Size(width: Double(width), height: Double(height))
    }

    /// Extra dimensions added around the content area by client-side GTK decorations (such as the title bar).
    private var decorationSize: Size {
        let width = gtk_widget_get_width(widget)
        let height = gtk_widget_get_height(widget)
        if width > 0, height > 0, let content = laidOutContentSize {
            return Size(width: max(0, Double(width) - content.width), height: max(0, Double(height) - content.height))
        }
        // Before layout completes, approximate decoration height from minimum window vs content height.
        var windowHeight: Int32 = 0
        var contentHeight: Int32 = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, &windowHeight, nil, nil, nil)
        gtk_widget_measure(content, GTK_ORIENTATION_VERTICAL, -1, &contentHeight, nil, nil, nil)
        return Size(width: 0, height: Double(max(0, windowHeight - contentHeight)))
    }

    /// Full bounds of the window's monitor (or the primary monitor before mapping); GTK 4 does not report panel/dock
    /// insets.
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

    /// The monitor containing the window, or the display's first monitor if unmapped (`nil` if no monitors exist).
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
        // Display retains the monitor list; drop our extra reference from g_list_model_get_item.
        g_object_unref(first)
        return OpaquePointer(first)
    }

    // MARK: Changes

    /// Sets the window title bar text.
    func setTitle(_ title: String) {
        gtk_window_set_title(window, title)
    }

    /// Resizes the content area via GTK 4's default window size (which includes client-side decorations).
    ///
    /// GTK only applies default-size changes to a mapped window when its surface is re-presented with the updated
    /// layout, without altering activation. Because compositor configure events in flight can override the new size,
    /// this method retries every 100 ms (up to 2 seconds) until the size takes effect or gives up (for example on
    /// maximised windows). Does nothing in full screen.
    func setContentSize(_ size: Size) {
        guard !isDestroyed, gtk_window_is_fullscreen(window) == 0 else {
            return
        }
        requestedSize = size
        resizeAttempts = 0
        applyRequestedSize()
    }

    /// Applies the requested size to GTK and schedules a verification timer if the window is mapped.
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

    /// Retries applying the requested size if GTK has not laid out with it yet, or stops after 20 attempts.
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
            // Report the size that remained, since no new frame paint may follow.
            framePainted()
        }
    }

    /// Displays the window and attempts to activate it (unminimising if needed).
    func present() {
        gtk_window_present(window)
    }

    /// Displays a status item window using any XDG activation token provided by the panel for focus on Wayland.
    func presentForStatusItem() {
        if let token = GTKStatusItem.takeActivationToken() {
            gtk_window_set_startup_id(window, token)
        }
        gtk_window_present(window)
    }

    /// Displays and unminimises the window and attempts to focus it when permitted by the display server.
    ///
    /// On Wayland, focus requires a valid activation token from user input in a currently focused window; GNOME treats
    /// unprompted focus requests (even between windows of the same app) as an attention-demanding notification. To
    /// avoid noisy notifications or redundant requests, visible windows are not re-presented on Wayland, or on X11 when
    /// already active or when no window of the app holds focus.
    ///
    /// An exception is activation triggered by a secondary instance passing an XDG activation token (e.g. when launched
    /// to open a URL), or by a click on a notification, whose server gives one: the token is applied before presenting
    /// so the compositor grants focus.
    func activate() {
        if let token = GTKInstanceChannel.takeActivationToken() ?? NotificationServer.takeActivationToken() {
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

    /// Whether the window surface is currently minimised.
    private var isMinimized: Bool {
        gdk_toplevel_get_state(surface).rawValue & GDK_TOPLEVEL_STATE_MINIMIZED.rawValue != 0
    }

    /// Requests minimisation (compositors may ignore it, and Wayland does not report refusal).
    func minimize() {
        guard !isDestroyed else {
            return
        }
        gtk_window_minimize(window)
    }

    /// Unminimises if needed and maximises the window when resizable.
    func maximize() {
        guard !isDestroyed, gtk_window_get_resizable(window) != 0 else {
            return
        }
        if isMinimized {
            gtk_window_unminimize(window)
        }
        gtk_window_maximize(window)
    }

    /// Unminimises, exits full screen, or unmaximises the window back to its normal state.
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

    /// Unminimises if needed and requests full screen when resizable (compositors may ignore it).
    func enterFullScreen() {
        guard !isDestroyed, gtk_window_get_resizable(window) != 0 else {
            return
        }
        if isMinimized {
            gtk_window_unminimize(window)
        }
        hasAskedForFullScreen = true
        gtk_window_fullscreen(window)
    }

    /// Unminimises if needed and leaves full screen.
    func exitFullScreen() {
        guard !isDestroyed, hasAskedForFullScreen || gtk_window_is_fullscreen(window) != 0 else {
            return
        }
        hasAskedForFullScreen = false
        if isMinimized {
            gtk_window_unminimize(window)
        }
        gtk_window_unfullscreen(window)
    }

    /// Hides the window without destroying it.
    func hide() {
        gtk_widget_set_visible(widget, 0)
        isLaidOutSinceShown = false
        updateMouse(isInside: false)
    }

    /// Disconnects signals, detaches overlays, and destroys the GTK window; subsequent calls are no-ops.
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
        edges?.disconnect()
        edges = nil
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
        removeHotkeys()
        gtk_window_destroy(window)
        g_object_unref(window)
    }

    // MARK: Menu bar

    /// Replaces the window's menu bar, actions, and shortcuts, showing the bar when `showsBar` is `true` while
    /// preserving content size.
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

    /// Action group prefix used by menu bar items.
    private static let actionPrefix = "swiftduet"

    /// Builds a `GMenuModel` from `items`, grouping items between separators into sections and wiring actions and
    /// menu-first shortcuts.
    private func menu(
        of items: [GTKMenuItem],
        actions: UnsafeMutablePointer<GSimpleActionGroup>,
        shortcuts: OpaquePointer
    ) -> UnsafeMutablePointer<GMenuModel> {
        let menu = g_menu_new()!
        var section = g_menu_new()!
        var isEmpty = true
        /// Appends the current non-empty section to `menu` and begins a fresh section.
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

    /// Handles activation of a menu bar item or its shortcut.
    fileprivate func menuActionActivated(_ action: OpaquePointer?) {
        guard let action, let name = g_action_get_name(action).map({ String(cString: $0) }),
              let id = MenuItemID(name.dropFirst("item".count)) else {
            return
        }
        send(.menuItemChosen(id))
    }

    // MARK: Hotkeys

    /// Action group prefix used by the window's hotkeys.
    static let hotkeyPrefix = "swiftduet-hotkeys"

    /// Replaces the shortcuts that the window takes ahead of the web page without a menu item.
    func setHotkeys(_ hotkeys: [GTKHotkey]) {
        guard !isDestroyed else {
            return
        }
        removeHotkeys()
        guard !hotkeys.isEmpty, let actions = g_simple_action_group_new(),
              let shortcuts = gtk_shortcut_controller_new() else {
            return
        }
        hotkeyActions = actions
        hotkeyShortcuts = shortcuts
        for hotkey in hotkeys {
            let name = "hotkey\(hotkey.number)"
            guard let action = g_simple_action_new(name, nil) else {
                continue
            }
            signals.connect(
                UnsafeMutableRawPointer(action),
                "activate",
                handleHotkeyAction as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void
            )
            g_action_map_add_action(OpaquePointer(actions), action)
            g_object_unref(UnsafeMutableRawPointer(action))
            let modifiers = GdkModifierType(rawValue: hotkey.shortcut.modifiers)
            if let trigger = gtk_keyval_trigger_new(hotkey.shortcut.keyval, modifiers),
               let named = gtk_named_action_new("\(Self.hotkeyPrefix).\(name)"),
               let shortcut = gtk_shortcut_new(trigger, named) {
                gtk_shortcut_controller_add_shortcut(shortcuts, shortcut)
            }
        }
        // A modal dialog blocks them, as it does the menu bar's.
        let phase = dialogLayer == nil ? GTK_PHASE_CAPTURE : GTK_PHASE_NONE
        gtk_event_controller_set_propagation_phase(shortcuts, phase)
        gtk_widget_insert_action_group(widget, Self.hotkeyPrefix, OpaquePointer(actions))
        gtk_widget_add_controller(widget, shortcuts)
    }

    /// Takes away the window's hotkeys.
    private func removeHotkeys() {
        if let hotkeyActions {
            gtk_widget_insert_action_group(widget, Self.hotkeyPrefix, nil)
            g_object_unref(UnsafeMutableRawPointer(hotkeyActions))
            self.hotkeyActions = nil
        }
        if let hotkeyShortcuts {
            gtk_widget_remove_controller(widget, hotkeyShortcuts)
            self.hotkeyShortcuts = nil
        }
    }

    /// Handles the press of one of the window's hotkeys.
    fileprivate func hotkeyActionActivated(_ action: OpaquePointer?) {
        guard let action, let name = g_action_get_name(action).map({ String(cString: $0) }),
              let number = MenuItemID(name.dropFirst("hotkey".count)) else {
            return
        }
        send(.hotkeyPressed(number))
    }

    // MARK: Modal dialogs

    /// Displays a modal dialog overlay above the menu bar and content (unminimising first if needed) and blocks input
    /// and menu shortcuts until removed.
    ///
    /// - Parameters:
    ///   - layer: Backdrop overlay widget spanning the window's content area.
    ///   - focus: Initial dialog widget to receive keyboard focus.
    ///   - defaultWidget: Widget activated when Return is pressed in text fields (such as the primary button).
    /// - Returns: `true` if shown, or `false` if the window is destroyed or already presenting a dialog.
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
        // The edges stay on top: a dialog doesn't stop the user from resizing the window.
        gtk_widget_insert_before(layer, overlay, edges?.strips.first)
        blockColumn(true)
        for host in overlays {
            block(host, true)
        }
        gtk_window_set_default_widget(window, defaultWidget)
        // Unminimising re-presents the surface, which is unnecessary when the window is already visible.
        if isMinimized {
            gtk_window_unminimize(window)
        }
        if let focus {
            gtk_widget_grab_focus(focus)
        }
        return true
    }

    /// Removes the active modal dialog layer and restores input, shortcuts, and keyboard focus to the webview.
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

    /// Whether the menu bar and webview currently accept pointer and keyboard input (i.e. no modal dialog is shown).
    var acceptsInput: Bool {
        gtk_widget_get_can_target(column) != 0 && gtk_widget_get_can_focus(column) != 0
            && shortcuts.map { gtk_event_controller_get_propagation_phase($0) != GTK_PHASE_NONE } ?? true
    }

    /// Blocks or unblocks pointer, focus, and shortcut input on the menu bar and content container.
    private func blockColumn(_ isBlocked: Bool) {
        gtk_widget_set_can_target(column, isBlocked ? 0 : 1)
        gtk_widget_set_can_focus(column, isBlocked ? 0 : 1)
        if let menuBar {
            gtk_widget_set_sensitive(menuBar, isBlocked ? 0 : 1)
        }
        if let shortcuts {
            gtk_event_controller_set_propagation_phase(shortcuts, isBlocked ? GTK_PHASE_NONE : GTK_PHASE_CAPTURE)
        }
        if let hotkeyShortcuts {
            gtk_event_controller_set_propagation_phase(hotkeyShortcuts, isBlocked ? GTK_PHASE_NONE : GTK_PHASE_CAPTURE)
        }
        gtk_window_set_handle_menubar_accel(window, isBlocked ? 0 : 1)
    }

    // MARK: Overlays

    /// Displays an overlay host widget above the webview and existing overlays (below any modal dialog), transferring
    /// it from any previous window or raising it to the top if already attached, and lazily creating its widget if
    /// needed.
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
        // Overlay children stack in insertion order; keep any modal dialog layer and the window's edges on top.
        gtk_widget_insert_before(widget, overlay, dialogLayer ?? edges?.strips.first)
        block(host, dialogLayer != nil)
        host.updateVisibility()
        gtk_widget_queue_allocate(overlay)
    }

    /// Detaches an overlay host while preserving its widget and state, returning focus to the page if needed.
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

    /// Recomputes an overlay's layout and visibility after its frame or hidden state changes, returning focus to the
    /// page if the overlay became hidden while focused.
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

    /// Whether keyboard focus currently resides on `host` or one of its descendant widgets.
    private func hasFocus(within host: GTKOverlayHost) -> Bool {
        guard let widget = host.widget, let focus = gtk_window_get_focus(window) else {
            return false
        }
        return focus == widget || gtk_widget_is_ancestor(focus, widget) != 0
    }

    /// Blocks or unblocks pointer and keyboard input on an overlay host while a modal dialog is displayed.
    private func block(_ host: GTKOverlayHost, _ isBlocked: Bool) {
        if let widget = host.widget {
            gtk_widget_set_can_target(widget, isBlocked ? 0 : 1)
            gtk_widget_set_can_focus(widget, isBlocked ? 0 : 1)
        }
    }

    /// Computes the allocation rectangle for an overlay host child within `GtkOverlay`, or returns `nil` for non-host
    /// children (such as modal dialog layers) so GTK positions them automatically.
    ///
    /// Coordinates are relative to the top-left of the webview (below any menu bar), clamped to ``farthestEdge``, and
    /// expanded if needed to satisfy the widget's minimum natural dimensions.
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

    /// Coordinate clamp limit in points for overlay host edges, staying safely within 32-bit integer bounds.
    static let farthestEdge: Int32 = 1_000_000

    /// Rounds and clamps a floating-point overlay edge coordinate to `[-farthestEdge, farthestEdge]`, mapping `NaN` to
    /// `0`.
    private static func edge(_ position: Double) -> Int32 {
        guard !position.isNaN else {
            return 0
        }
        let farthest = Double(farthestEdge)
        return .init(min(max(position.rounded(), -farthest), farthest))
    }

    // MARK: Icon

    /// Sets the window icon from PNG data, logging a warning if the image cannot be decoded.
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

    /// Decodes PNG bytes into a retained `GdkTexture` (caller must unref), or returns `nil` if invalid.
    static func texture(fromPNG png: Data) -> OpaquePointer? {
        guard png.starts(with: Clipboard.pngSignature) else {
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

    /// CSS class applied to transparent (non-opaque) windows.
    private static let transparentClass = "swiftduet-transparent"

    /// Registers the transparent window CSS rule on first call.
    private static func prepareTransparency() {
        _ = isTransparencyPrepared
    }

    /// Whether the transparent window CSS provider has been installed on the default display.
    private static let isTransparencyPrepared =
        GTKStyle.add("window.\(transparentClass) { background: transparent; }")

    /// Colours, as `RRGGBB`, whose window CSS rule is installed on the default display.
    private nonisolated(unsafe) static var backgroundColors: Set<String> = []

    /// Returns the CSS class painting a window's background in `color` (ignoring its alpha channel), installing its
    /// rule on the default display on first use.
    private static func backgroundClass(of color: Color) -> String {
        let digits = String(color.hexWithoutAlpha.dropFirst())
        let name = "swiftduet-background-\(digits)"
        if !backgroundColors.contains(digits), GTKStyle.add("window.\(name) { background: #\(digits); }") {
            backgroundColors.insert(digits)
        }
        return name
    }

    // MARK: Drag regions

    /// Records the active primary button press on the content area so HTML drag regions can initiate a window move,
    /// without consuming the event from the web page.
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

    /// Releases any stored primary button press event.
    private func forgetPress() {
        if let press {
            gdk_event_unref(press)
            self.press = nil
        }
    }

    /// Performs a drag-region move (single click) or title-bar double-click action using the active button press.
    ///
    /// Requiring an unreleased captured primary press prevents unprompted scripts from moving the window.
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
            // Once the compositor begins moving the window, the button release bypasses the web page.
            forgetPress()
        case 2:
            doubleClickTitleBar(press)
        default:
            break
        }
    }

    /// Executes the desktop's configured `gtk-titlebar-double-click` action (toggle maximise, minimise, lower, window
    /// menu, or nothing).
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

    /// Forwards a window close request if the window is deletable.
    fileprivate func closeRequested() {
        if isDeletable {
            send(.closeRequested)
        }
    }

    /// Whether the window is free-sized (not maximised, full screen, or compositor-tiled).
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

    /// Reports content area size changes after a frame paints.
    ///
    /// On X11, stale configure replies for sizes set while hidden can arrive after a new size was requested upon
    /// showing, causing GTK to snap back to the old size. If the first post-show layout differs from `requestedSize`,
    /// this reasserts the requested size until it sticks.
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
            // GTK has not laid out the window at the requested size yet.
            return
        }
        requestedSize = nil
        insistsOnRequestedSize = false
        if size != reportedSize {
            reportedSize = size
            send(.resized(size))
        }
    }

    /// Broadcasts window active, minimised, maximised, restored, and full-screen state transitions.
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
        let isFullScreen = gtk_window_is_fullscreen(window) != 0
        let isMaximized = gtk_window_is_maximized(window) != 0 || isFullScreen
        edges?.setVisible(!isMaximized)
        let displayState: DisplayState = isMinimized ? .minimized : isMaximized ? .maximized : .normal
        if displayState != self.displayState {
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
        if isFullScreen != self.isFullScreen {
            self.isFullScreen = isFullScreen
            send(.fullScreenChanged(isFullScreen))
        }
    }

    /// Emits mouse enter/leave events when pointer presence over the content area changes.
    fileprivate func updateMouse(isInside: Bool) {
        guard isInside != isMouseInside else {
            return
        }
        isMouseInside = isInside
        send(isInside ? .mouseEntered : .mouseLeft)
    }
}

// MARK: - Signal handlers

/// `GtkWindow::close-request` handler; vetoes immediate close so the owner decides.
private func handleCloseRequest(_ window: gpointer?, _ data: gpointer?) -> gboolean {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.closeRequested()
    return 1
}

/// `GObject::notify` handler for `maximized`, `fullscreened`, `is-active`, and surface `state`.
private func handleStateChange(_ object: gpointer?, _ property: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.stateChanged()
}

/// `GdkFrameClock::after-paint` handler.
private func handlePaint(_ clock: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.framePainted()
}

/// `GtkEventControllerMotion::enter` handler.
private func handleMouseEnter(_ controller: gpointer?, _ x: Double, _ y: Double, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.updateMouse(isInside: true)
}

/// `GtkDropTargetAsync::accept` handler: accepts a drag that carries files or an image, which the window takes before
/// WebKitGTK, and rejects any other, which goes on to WebKitGTK.
private func handleDropAccept(_ target: gpointer?, _ drop: OpaquePointer?, _ data: gpointer?) -> gboolean {
    guard let drop else {
        return 0
    }
    return DropOffer(drop) == nil ? 0 : 1
}

/// `GtkDropTargetAsync::drag-enter` and `GtkDropTargetAsync::drag-motion` handler: tells Swift where a drag that
/// carries
/// files or an image is, and offers to copy them; GTK's thread never waits for Swift, so a page that can't take them
/// yet ignores the drop.
private func handleFileDragMotion(
    _ target: gpointer?,
    _ drop: OpaquePointer?,
    _ x: Double,
    _ y: Double,
    _ data: gpointer?
) -> GdkDragAction {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.fileDragMoved(to: Point(x: x, y: y))
    return GDK_ACTION_COPY
}

/// `GtkDropTargetAsync::drag-leave` handler: tells Swift that a drag that carries files or an image left the page.
private func handleFileDragLeave(_ target: gpointer?, _ drop: OpaquePointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.fileDragMoved(to: nil)
}

/// `GtkDropTargetAsync::drop` handler: reads what was dropped on the page and gives it to Swift.
private func handleFileDrop(
    _ target: gpointer?,
    _ drop: OpaquePointer?,
    _ x: Double,
    _ y: Double,
    _ data: gpointer?
) -> gboolean {
    guard let drop, let window = SignalReceiver.object(from: data, as: GTKWindow.self) else {
        return 0
    }
    return window.receiveDrop(drop, at: Point(x: x, y: y)) ? 1 : 0
}

// MARK: - DropOffer

/// What a drag offers that a window takes before WebKitGTK: files, and the format of an image.
private struct DropOffer {
    /// The MIME type of images without a type, as Chromium drags them.
    static let octetStream = "application/octet-stream"

    /// Whether the drag offers a file list, such as `text/uri-list`.
    let hasFiles: Bool
    /// The first `image/` format the drag offers, or else `application/octet-stream`, or `nil` for neither.
    let imageType: String?

    /// Reads what `drop` offers, or returns `nil` if it offers neither files nor an image, or if it comes from this
    /// application, such as a drag of one of the page's own elements.
    init?(_ drop: OpaquePointer) {
        guard gdk_drop_get_drag(drop) == nil, let formats = gdk_drop_get_formats(drop) else {
            return nil
        }
        let types = gdk_content_formats_union_deserialize_gtypes(gdk_content_formats_ref(formats))
        defer { gdk_content_formats_unref(types) }
        hasFiles = gdk_content_formats_contain_gtype(types, gdk_file_list_get_type()) != 0
        var count: gsize = 0
        var offered: [String] = []
        if let mimeTypes = gdk_content_formats_get_mime_types(formats, &count) {
            offered = (0 ..< Int(count)).compactMap { mimeTypes[$0].map { String(cString: $0) } }
        }
        imageType = offered
            .first { $0.hasPrefix("image/") } ?? (offered.contains(Self.octetStream) ? Self.octetStream : nil)
        if !hasFiles, imageType == nil {
            return nil
        }
    }
}

// MARK: - DropReading

/// Reads, on GTK's thread, what a drag dropped on a window's webview: its files, or, if it has none, as a browser's
/// link to a web page gives none, its image. Finishes the drop once it has been read, and gives it to Swift.
private final class DropReading {
    /// The window whose webview the drag was dropped on.
    private let window: GTKWindow
    /// The drop, referenced until it finishes.
    private let drop: OpaquePointer
    /// Where it was dropped, in the page's CSS pixels.
    private let point: Point
    /// What the drag offers.
    private let offer: DropOffer

    /// Prepares to read `drop`, keeping a reference to it.
    init(window: GTKWindow, drop: OpaquePointer, point: Point, offer: DropOffer) {
        self.window = window
        self.drop = drop
        self.point = point
        self.offer = offer
        g_object_ref(UnsafeMutableRawPointer(drop))
    }

    /// Starts reading the files, or the image if the drag offers no files.
    func start() {
        if offer.hasFiles {
            readFiles()
        }
        else {
            readImage()
        }
    }

    /// Reads the drag's file list.
    private func readFiles() {
        let box = CallbackBox<OpaquePointer?> { result in
            self.filesRead(result)
        }
        gdk_drop_read_value_async(
            drop,
            gdk_file_list_get_type(),
            G_PRIORITY_DEFAULT,
            nil,
            handleAsyncResult,
            box.retainedData()
        )
    }

    /// Gives Swift the files that are local, or reads the image if there are none, as when a browser's link offers
    /// a web page's address as `text/uri-list`.
    private func filesRead(_ result: OpaquePointer?) {
        var error: UnsafeMutablePointer<GError>?
        var urls: [URL] = []
        if let value = gdk_drop_read_value_finish(drop, result, &error), let boxed = g_value_get_boxed(value) {
            // Only the GSList container needs freeing; its GFile elements belong to the GValue.
            let files = gdk_file_list_get_files(OpaquePointer(boxed))
            defer { g_slist_free(files) }
            var node = files
            while let current = node {
                if let file = current.pointee.data, let url = url(ofFile: OpaquePointer(file)), url.isFileURL {
                    urls.append(url)
                }
                node = current.pointee.next
            }
        }
        else if let problem = takeMessage(of: error) {
            SDLogger.swiftDuet.warning("The files dropped on a window can't be read: \(problem)")
        }
        if !urls.isEmpty {
            finish(.files(urls))
        }
        else {
            readImage()
        }
    }

    /// Opens the drag's image, in its first `image/` format or as `application/octet-stream`.
    private func readImage() {
        guard let imageType = offer.imageType else {
            return finish(nil)
        }
        let box = CallbackBox<OpaquePointer?> { result in
            self.imageOpened(result)
        }
        imageType.withCString { type in
            var types: [UnsafePointer<CChar>?] = [type, nil]
            types.withUnsafeMutableBufferPointer { types in
                gdk_drop_read_async(
                    drop,
                    types.baseAddress,
                    G_PRIORITY_DEFAULT,
                    nil,
                    handleAsyncResult,
                    box.retainedData()
                )
            }
        }
    }

    /// Reads the opened image's stream into memory, without waiting on GTK's thread, whose main loop the transfer may
    /// need.
    private func imageOpened(_ result: OpaquePointer?) {
        var error: UnsafeMutablePointer<GError>?
        guard let stream = gdk_drop_read_finish(drop, result, nil, &error) else {
            SDLogger.swiftDuet.warning(
                "The image dropped on a window can't be read: \(takeMessage(of: error) ?? "unknown error")"
            )
            return finish(nil)
        }
        guard let output = g_memory_output_stream_new_resizable() else {
            g_object_unref(stream)
            return finish(nil)
        }
        let box = CallbackBox<OpaquePointer?> { result in
            self.imageRead(result, into: output)
        }
        g_output_stream_splice_async(
            output,
            stream,
            CGTKSpliceCloseStreams,
            G_PRIORITY_DEFAULT,
            nil,
            handleAsyncResult,
            box.retainedData()
        )
        g_object_unref(stream)
    }

    /// Gives Swift the image read into `output`, with its type, which for `application/octet-stream` comes from its
    /// first bytes, ignoring anything that isn't a PNG, JPEG, GIF, WebP or BMP image.
    private func imageRead(_ result: OpaquePointer?, into output: UnsafeMutablePointer<GOutputStream>) {
        defer { g_object_unref(output) }
        var error: UnsafeMutablePointer<GError>?
        guard g_output_stream_splice_finish(output, result, &error) >= 0 else {
            SDLogger.swiftDuet.warning(
                "The image dropped on a window can't be read: \(takeMessage(of: error) ?? "unknown error")"
            )
            return finish(nil)
        }
        guard let bytes = g_memory_output_stream_steal_as_bytes(gObject(UnsafeMutableRawPointer(output))) else {
            return finish(nil)
        }
        defer { g_bytes_unref(bytes) }
        var size: gsize = 0
        let data = g_bytes_get_data(bytes, &size).map { Data(bytes: $0, count: Int(size)) } ?? Data()
        let declared = offer.imageType == DropOffer.octetStream ? nil : offer.imageType
        guard !data.isEmpty, let type = declared ?? ImageSignature.mimeType(of: data) else {
            SDLogger.swiftDuet.warning("What was dropped on a window isn't an image that SwiftDuet recognises")
            return finish(nil)
        }
        finish(.image(data, type: type))
    }

    /// Finishes the drop, as a copy if there's something to give Swift, which then receives it, or as a failure.
    private func finish(_ dropped: Dropped?) {
        gdk_drop_finish(drop, dropped == nil ? CGTKDragActionNone : GDK_ACTION_COPY)
        if let dropped {
            window.dropped(dropped, at: point)
        }
        g_object_unref(UnsafeMutableRawPointer(drop))
    }
}

/// `GSourceOnceFunc` callback that checks whether a requested window resize took effect.
private func handleResizeCheck(_ data: gpointer?) {
    CallbackBox<Void>.call(data, with: ())
}

/// Capture-phase `GtkEventControllerLegacy::event` handler; inspects presses without blocking delivery to the page.
private func handlePress(_ controller: gpointer?, _ event: OpaquePointer?, _ data: gpointer?) -> gboolean {
    if let event {
        SignalReceiver.object(from: data, as: GTKWindow.self)?.pressed(event)
    }
    return 0
}

/// `GSimpleAction::activate` handler for menu bar items.
private func handleMenuAction(_ action: gpointer?, _ parameter: OpaquePointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.menuActionActivated(action.map(OpaquePointer.init))
}

/// `GSimpleAction::activate` handler for the window's hotkeys.
private func handleHotkeyAction(_ action: gpointer?, _ parameter: OpaquePointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.hotkeyActionActivated(action.map(OpaquePointer.init))
}

/// `GtkOverlay::get-child-position` handler positioning overlay hosts and leaving dialog layers to GTK.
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

/// `GtkEventControllerMotion::leave` handler.
private func handleMouseLeave(_ controller: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKWindow.self)?.updateMouse(isInside: false)
}
