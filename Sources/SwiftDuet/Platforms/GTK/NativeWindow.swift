import Foundation

// MARK: - NativeWindow

/// The GTK window of an attached ``Window``, which shows its ``WebKitGTKWebView``.
///
/// The window, a ``GTKWindow``, is on GTK's thread: this object asks it for what it needs, and turns its events, which
/// arrive a moment after they happen, into the owner's. GTK 4 doesn't let applications know or choose where their
/// windows are, so the window has no position.
///
/// A ``StatusItem``'s window has no frame and hides when it loses the focus, as the windows of the panel's icons do,
/// and the desktop chooses where it goes.
@MainActor
final class NativeWindow {
    /// The window this native window belongs to.
    private weak var owner: Window?
    /// GTK's window, on GTK's thread.
    let window: GTKWindow
    /// The webview that shows the page.
    let webView: WebKitGTKWebView
    /// Passes on the window's events.
    private let events = EventRelay<GTKWindow.Event>()
    /// Whether the window was shown and not hidden since.
    private(set) var isShown = false
    /// The window's own menu bar, or `nil` if it has none.
    private var ownMenuBar: ResolvedMenuBar?
    /// The menu bar that the window shows: its own, the application's, or none.
    private var shownMenuBar: ResolvedMenuBar?
    /// The menus last given to GTK's window, so that a menu bar that didn't change isn't made again.
    private(set) var shownMenus: [GTKMenuItem] = []
    /// Whether the window can be closed, without which Close is disabled.
    private let canClose: Bool
    /// Whether the window has a frame, without which its menu bar isn't shown, though its shortcuts work.
    private let hasFrame: Bool
    /// The overlays above the page, from the bottom up.
    private(set) var overlays: [GTKOverlay] = []

    /// Creates the hidden native window and webview for `owner`, with the given content size, the configuration's Linux
    /// settings and its own menu bar, with a page that shares the web process of `peer`'s if it's given, and works out
    /// where `place` says it goes, which GTK doesn't let it choose.
    init(
        owner: Window,
        size: Size,
        configuration: WindowConfiguration,
        menuBar: ResolvedMenuBar?,
        sharingWebProcessWith peer: NativeWindow?,
        place: (NativeWindow) -> Point
    ) {
        self.owner = owner
        ownMenuBar = menuBar
        let settings = configuration.gtk
        let isStatusItemWindow = owner.statusItem != nil
        canClose = settings.isDeletable || isStatusItemWindow
        hasFrame = settings.isDecorated && !isStatusItemWindow
        webView = WebKitGTKWebView(
            owner: owner,
            drawsBackground: settings.webViewDrawsBackground,
            backgroundColor: settings.backgroundColor,
            isInspectable: settings.webViewIsInspectable,
            sharingProcessWith: peer?.webView
        )
        var options = isStatusItemWindow ? Self.statusItemWindowOptions : Self.options(of: settings)
        options.title = owner.title
        options.acceptsFileDrops = settings.webViewAcceptsFileDrops
        options.contentSize = size
        let view = webView.view
        let send = events.sink()
        let windowOptions = options
        window = GTKThread.sync {
            GTKWindow(windowOptions, content: view.widget, send: send)
        }
        events.handle = { [weak self] event in
            self?.pass(event)
        }
        if !isStatusItemWindow {
            Desktop.shared.platform.menuBar.windowWillAttach(owner)
            showMenuBar()
        }
        _ = place(self)
        let window = window
        webView.openExternally = { url in
            GTKThread.post {
                SystemLauncher.open(url, over: window)
            }
        }
    }

    /// Converts `settings` into ``GTKWindow/Options``.
    private static func options(of settings: GTK4WindowConfiguration) -> GTKWindow.Options {
        var options = GTKWindow.Options()
        options.minimumContentSize = settings.minimumContentSize
        options.transientFor = settings.transientFor?.native?.window
        options.followsActiveWindow = settings.isTransientForActiveWindow
        options.isResizable = settings.isResizable
        options.isDeletable = settings.isDeletable
        options.isDecorated = settings.isDecorated
        options.isOpaque = settings.isOpaque
        options.backgroundColor = settings.backgroundColor
        options.pngIcon = settings.pngIcon
        return options
    }

    /// Window options used for status item popup windows (frameless and non-resizable).
    private static var statusItemWindowOptions: GTKWindow.Options {
        var options = GTKWindow.Options()
        options.isResizable = false
        options.isDecorated = false
        return options
    }

    /// Dispatches an incoming GTK window event to the owning ``Window``.
    private func pass(_ event: GTKWindow.Event) {
        guard let owner, owner.native === self else {
            return
        }
        switch event {
        case .closeRequested: owner.requestClose()
        case let .resized(size): owner.didResize(to: size)
        case .minimized: owner.displayStateDidChange(to: .minimized)
        case .maximized: owner.displayStateDidChange(to: .maximized)
        case .restored: owner.displayStateDidChange(to: .normal)
        case let .fullScreenChanged(isFullScreen): owner.fullScreenDidChange(to: isFullScreen)
        case .focused: owner.focusGained()
        case .unfocused:
            hideFromStatusItem()
            owner.didLoseFocus()
        case .mouseEntered: owner.mouseDidEnter()
        case .mouseLeft: owner.mouseDidLeave()
        case let .menuItemChosen(id): menuItemChosen(id)
        case let .hotkeyPressed(number): owner.resolvedHotkeys.hotkey(number)?.action()
        case let .fileDragMoved(point): owner.fileDragMoved(to: point)
        case let .dropped(dropped, point): owner.dropped(dropped, at: point)
        }
    }

    // MARK: Menu bar

    /// Replaces the window's custom menu bar, or clears it when `bar` is `nil`.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        ownMenuBar = bar
        showMenuBar()
    }

    /// Applies the window's own menu bar, the application menu bar (if this window hosts it), or none. Borderless
    /// windows hide the menu bar visually while preserving its keyboard shortcuts.
    func showMenuBar() {
        let bar = ownMenuBar ?? owner.flatMap { Desktop.shared.platform.menuBar.bar(in: $0) }
        shownMenuBar = bar
        let menus = bar?.menus.map { GTKMenuItem($0, canClose: canClose) } ?? []
        guard menus != shownMenus else {
            return
        }
        shownMenus = menus
        let showsBar = hasFrame
        GTKThread.post(to: window) { $0.setMenuBar(menus, showsBar: showsBar) }
    }

    /// Executes the chosen menu bar item, ignoring stale IDs if the menu has changed.
    private func menuItemChosen(_ id: MenuItemID) {
        shownMenuBar?.choose(id) { standard in
            if standard == .close, canClose {
                owner?.requestClose()
            }
            else if let command = standard.editCommand {
                webView.performEdit(command)
            }
        }
    }

    /// Replaces the hotkeys that the window takes before its page.
    func setHotkeys(_ hotkeys: ResolvedHotkeys) {
        let hotkeys = hotkeys.hotkeys.map { GTKHotkey(number: $0.number, shortcut: .init($0.shortcut)) }
        GTKThread.post(to: window) { $0.setHotkeys(hotkeys) }
    }

    // MARK: Window

    /// Current window and monitor geometry queried synchronously from the GTK thread.
    private var geometry: GTKWindow.Geometry {
        let window = window
        return GTKThread.sync {
            window.geometry
        }
    }

    /// Content area size in points.
    var contentSize: Size {
        geometry.contentSize
    }

    /// Always `nil` on GTK 4 because Wayland/GTK 4 does not expose global window coordinates to applications.
    var position: Point? {
        nil
    }

    /// Window frame including decorations; origin defaults to the monitor's top-left corner because GTK 4 does not
    /// report global window positions.
    var frame: Rect {
        let geometry = geometry
        let content = geometry.contentSize
        let decoration = geometry.decorationSize
        return Rect(
            origin: geometry.screenArea.origin,
            size: Size(width: content.width + decoration.width, height: content.height + decoration.height)
        )
    }

    /// Full monitor work area reported by GTK 4 (excluding panel/dock insets, which GTK 4 does not expose separately).
    var screenArea: Rect {
        geometry.screenArea
    }

    /// No-op on Linux because non-rectangular window shaping is not supported on GTK 4.
    func updateShape() {
    }

    /// Updates the window title bar text.
    func setTitle(_ title: String) {
        GTKThread.post(to: window) { $0.setTitle(title) }
    }

    /// Resizes the window's content area.
    func setContentSize(_ size: Size) {
        GTKThread.post(to: window) { $0.setContentSize(size) }
    }

    /// No-op on Linux because GTK 4 does not allow applications to position windows explicitly.
    func setPosition(_ position: Point) {
    }

    /// Displays the window and attempts to make it active.
    func show() {
        present { $0.present() }
    }

    /// Shows and unminimizes the window, attempting to activate it.
    func activate() {
        present { $0.activate() }
    }

    /// Shows the window with `presentOrdinary`, or as a panel icon's window if it's a status item's.
    private func present(_ presentOrdinary: @escaping @Sendable (GTKWindow) -> Void) {
        isShown = true
        GTKThread.post(to: window, owner?.statusItem == nil ? presentOrdinary : { $0.presentForStatusItem() })
    }

    /// Hides a status item popover window on focus loss and records the timestamp in case focus was stolen by clicking
    /// the status icon itself.
    private func hideFromStatusItem() {
        guard let owner, let statusItem = owner.statusItem, isShown else {
            return
        }
        owner.hide()
        statusItem.native?.windowDidHideOnLosingFocus()
    }

    /// Hides the window without closing or destroying it.
    func hide() {
        isShown = false
        GTKThread.post(to: window) { $0.hide() }
    }

    /// Requests that the desktop environment minimize the window.
    func minimize() {
        GTKThread.post(to: window) { $0.minimize() }
    }

    /// Requests that the desktop environment maximize the window (if resizable).
    func maximize() {
        GTKThread.post(to: window) { $0.maximize() }
    }

    /// Unminimizes or unmaximizes the window back to its normal state.
    func restore() {
        GTKThread.post(to: window) { $0.restore() }
    }

    /// Requests that the desktop environment make the window full screen (if resizable).
    func enterFullScreen() {
        GTKThread.post(to: window) { $0.enterFullScreen() }
    }

    /// Takes the window out of full screen.
    func exitFullScreen() {
        GTKThread.post(to: window) { $0.exitFullScreen() }
    }

    /// No-op: GTK 4 offers no cross-desktop user attention request API.
    func requestAttention(_ request: AttentionRequest) {
    }

    /// No-op: paired with ``requestAttention(_:)``.
    func cancelAttentionRequest() {
    }

    /// Tears down the native window and webview after detaching overlays so they can be reused in another window. The
    /// window cannot be used afterwards.
    func tearDown() {
        isShown = false
        events.handle = nil
        removeOverlays { _ in true }
        webView.tearDown()
        GTKThread.post(to: window) { $0.destroy() }
    }

    // MARK: Overlays

    /// Attaches `overlay` above the web page and existing overlays, or moves it to the top if already attached.
    func addOverlay(_ overlay: GTKOverlay) {
        forgetOverlay(overlay)
        overlays.append(overlay)
        overlay.add(to: self)
    }

    /// Removes overlays matching `shouldBeRemoved`, evaluated bottom-to-top.
    func removeOverlays(where shouldBeRemoved: (GTKOverlay) -> Bool) {
        for overlay in overlays where shouldBeRemoved(overlay) {
            forgetOverlay(overlay)
            overlay.remove()
        }
    }

    /// Drops `overlay` from ``overlays`` without detaching its widget when ownership is transferring to another window.
    func forgetOverlay(_ overlay: GTKOverlay) {
        overlays.removeAll { $0 === overlay }
    }

    // MARK: Page

    /// Loads `page` into the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Sets the webview opacity (`0` to `1`).
    func setWebViewOpacity(_ opacity: Double) {
        GTKThread.post(to: webView.view) { $0.setOpacity(opacity) }
    }

    /// Measures a content size fitting the loaded page, clamped to the current monitor area and `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        let geometry = geometry
        let screen = geometry.screenArea.size
        let decoration = geometry.decorationSize
        let available = Size(width: screen.width - decoration.width, height: screen.height - decoration.height)
        webView.measurePage(
            minimum: minimum,
            maximum: Window.clamp(available, minimum: nil, maximum: largest),
            completion: completion
        )
    }

    /// Begins a window drag (one click) or title-bar double-click action triggered from a real pointer press in an HTML
    /// drag region.
    func dragRegionPressed(clicks: Int) {
        GTKThread.post(to: window) { $0.pressTitleBar(clicks: clicks) }
    }
}
