import Foundation
import WindowsLayer

// MARK: - NativeWindow

/// Windows native window backing an attached ``Window`` and hosting its ``WebView2``.
///
/// Converts asynchronous WindowsLayer events into ``Window`` lifecycle callbacks and forwards page operations to the
/// webview. Sizes and positions are in points, with positions measured from the top-left corner of the primary monitor.
///
/// When attached to a ``StatusItem``, the window appears frameless beside the tray icon: floating above other windows,
/// omitted from the taskbar, and hidden automatically when it loses focus. Its title, position, and non-webview
/// configuration settings are ignored.
@MainActor
final class NativeWindow {
    /// Owning SwiftDuet window.
    private weak var owner: Window?
    /// Underlying `WLWindow` pointer, or `nil` once destroyed.
    private(set) var layerWindow: OpaquePointer?
    /// WebView2 instance displaying the window's page.
    let webView: WebView2
    /// Whether the window is currently shown.
    private(set) var isShown = false
    /// Window-specific menu bar, or `nil` to fall back to the application menu bar.
    private var ownMenuBar: ResolvedMenuBar?
    /// Menu bar currently displayed (either `ownMenuBar`, the application menu bar, or `nil`).
    private var shownMenuBar: ResolvedMenuBar?
    /// Previously applied menu items, cached to skip redundant menu bar rebuilds.
    private var shownMenus: [ResolvedMenuItem] = []
    /// Whether closing is enabled (disables the standard Close item when `false`).
    private let canClose: Bool
    /// Overlays currently stacked above the webview, in bottom-to-top z-order.
    private(set) var overlays: [Win32Overlay] = []

    /// Creates the hidden `WLWindow` and ``WebView2`` for `owner`, configures its initial menu bar, and positions it
    /// using `place`.
    ///
    /// WebView2 does not allow assigning a webview to another webview's render process, so `peer` is ignored (logged as
    /// a warning in debug builds).
    init(
        owner: Window,
        size: Size,
        configuration: WindowConfiguration,
        menuBar: ResolvedMenuBar?,
        sharingWebProcessWith peer: NativeWindow?,
        place: (NativeWindow) -> Point
    ) {
        self.owner = owner
        #if DEBUG
            if peer != nil {
                SDLogger.swiftDuet.warning(
                    "\(type(of: owner)): the page has a web process of its own, because WebView2 doesn't let an "
                        + "application choose the process of a webview"
                )
            }
        #endif
        let settings = configuration.win32
        ownMenuBar = menuBar
        canClose = settings.isCloseEnabled
        if settings.isOwnedByActiveWindow, settings.owner != nil {
            programmingError(
                "\(type(of: owner)) has both an owner and isOwnedByActiveWindow in its configuration's win32 settings; "
                    + "it keeps the owner"
            )
        }
        let context = WindowContext()
        let memory = LayerMemory()
        var options = Self.layerOptions(title: memory.text(owner.title))
        options.contentSize = WLSize(size)
        if owner.statusItem == nil {
            options.minimumContentSize = WLSize(settings.minimumClientSize)
            options.maximumContentSize = WLSize(settings.maximumClientSize)
            options.owner = settings.owner?.native?.layerWindow
            options.followsActiveWindow = settings.isOwnedByActiveWindow && settings.owner == nil
            options.hasFrame = settings.style.contains(.caption)
            options.canResize = settings.style.contains(.thickFrame)
            options.canMinimize = settings.style.contains(.minimizeBox)
            options.canMaximize = settings.style.contains(.maximizeBox)
            options.canClose = settings.isCloseEnabled
            options.isToolWindow = settings.extendedStyle.contains(.toolWindow)
            options.isTopmost = settings.extendedStyle.contains(.topmost)
            options.isOpaque = settings.isOpaque
            if let color = settings.backgroundColor {
                options.hasBackgroundColor = true
                options.backgroundColor = color.rgb
            }
            if let backdrop = settings.systemBackdrop {
                if settings.webViewDrawsBackground {
                    programmingError(
                        "\(type(of: owner)) has a systemBackdrop in its configuration's win32 settings, but the page "
                            + "covers it: set webViewDrawsBackground to false"
                    )
                }
                options.backdrop = backdrop.native
            }
            options.iconPath = memory.text(settings.icon?.windowsPath)
            if let png = settings.pngIcon {
                options.iconPNG = memory.bytes(png)
                options.iconPNGLength = png.count
            }
        }
        else {
            // Configure popup window flags matching standard system tray flyouts.
            options.hasFrame = false
            options.canResize = false
            options.canMinimize = false
            options.canMaximize = false
            options.isToolWindow = true
            options.isTopmost = true
        }
        let window: OpaquePointer
        do {
            // Keep `memory` alive until `WLWindowCreate` returns and has copied all strings and icon bytes.
            defer { withExtendedLifetime(memory) {
            } }
            window = try Self.createLayerWindow(&options, context: context)
        }
        catch {
            preconditionFailure("SwiftDuet: could not create a window: \(error)")
        }
        layerWindow = window
        let hasBackdrop = WLWindowHasBackdrop(window)
        #if DEBUG
            if options.backdrop != .none, !hasBackdrop {
                SDLogger.swiftDuet.warning(
                    "\(type(of: owner)): the window has no systemBackdrop, because it requires Windows 11 version 22H2"
                )
            }
        #endif
        webView = WebView2(
            owner: owner,
            window: window,
            drawsBackground: Self.webViewDrawsBackground(settings, hasBackdrop: hasBackdrop),
            backgroundColor: settings.backgroundColor,
            isInspectable: settings.webViewIsInspectable,
            acceptsFileDrops: settings.webViewAcceptsFileDrops
        )
        context.window = self
        if owner.statusItem == nil {
            // Set the menu bar before placing the window because it increases the outer frame height.
            Desktop.shared.platform.menuBar.windowWillAttach(owner)
            showMenuBar()
            setPosition(place(self))
        }
        WLWindowStartReporting(window)
        webView.openExternally = { url in
            Desktop.shared.platform.openExternally(url)
        }
    }

    isolated deinit {
        destroyLayerWindow()
    }

    // MARK: WindowsLayer helpers

    /// Default `WLWindowOptions` for an ordinary 800 x 600 window.
    ///
    /// - Parameter title: Null-terminated UTF-16 title string that must outlive `WLWindowCreate`.
    static func layerOptions(title: UnsafePointer<UInt16>) -> WLWindowOptions {
        .init(
            title: title,
            contentSize: WLSize(width: 800, height: 600),
            minimumContentSize: WLSize(nil),
            maximumContentSize: WLSize(nil),
            owner: nil,
            followsActiveWindow: false,
            hasFrame: true,
            canResize: true,
            canMinimize: true,
            canMaximize: true,
            canClose: true,
            isToolWindow: false,
            isTopmost: false,
            isOpaque: true,
            hasBackgroundColor: false,
            backgroundColor: 0,
            backdrop: .none,
            iconPath: nil,
            iconPNG: nil,
            iconPNGLength: 0
        )
    }

    /// Whether the webview draws its background: as `settings` say, except in an opaque window whose backdrop the
    /// system doesn't have (`hasBackdrop` is `false`), where the page would otherwise have nothing behind it.
    static func webViewDrawsBackground(_ settings: Win32WindowConfiguration, hasBackdrop: Bool) -> Bool {
        settings.webViewDrawsBackground || (settings.systemBackdrop != nil && settings.isOpaque && !hasBackdrop)
    }

    /// Creates a hidden `WLWindow` routing events to `context` once `context.window` is set.
    ///
    /// - Throws: ``WindowsError`` if window creation fails.
    private static func createLayerWindow(
        _ options: inout WLWindowOptions,
        context: WindowContext
    ) throws(WindowsError) -> OpaquePointer {
        let reference = Unmanaged.passRetained(context)
        var window: OpaquePointer?
        let result = WLWindowCreate(&options, receiveWindowEvent, reference.toOpaque(), &window)
        guard result >= 0, let window else {
            reference.release()
            throw WindowsError(result: result)
        }
        return window
    }

    /// Creates a standalone hidden `WLWindow` without an owning ``Window`` (used for off-screen tasks such as
    /// ``PrintWebView2``). Caller is responsible for calling `WLWindowDestroy`.
    ///
    /// - Parameter change: Closure to customize the default `WLWindowOptions`.
    /// - Throws: ``WindowsError`` if window creation fails.
    static func createLayerWindow(_ change: (inout WLWindowOptions) -> Void = { _ in }) throws(WindowsError)
        -> OpaquePointer {
        let memory = LayerMemory()
        var options = layerOptions(title: memory.text(""))
        change(&options)
        defer { withExtendedLifetime(memory) {
        } }
        return try createLayerWindow(&options, context: WindowContext())
    }

    /// Destroys `layerWindow` and its webview if still alive.
    private func destroyLayerWindow() {
        if let layerWindow {
            self.layerWindow = nil
            WLWindowDestroy(layerWindow)
        }
    }

    /// Current window geometry from WindowsLayer, or zeroed metrics once destroyed.
    private var geometry: WLWindowGeometry {
        layerWindow.map(WLWindowGetGeometry) ?? WLWindowGeometry()
    }

    /// Dispatches a `WLWindowEvent` from WindowsLayer to the owning ``Window``.
    fileprivate func receive(_ event: WLWindowEvent) {
        switch event.kind {
        case .closeRequested: owner?.requestClose()
        case .resized: owner?.didResize(to: Size(event.size))
        case .moved: owner?.didMove(to: Point(event.position))
        case .minimized: owner?.displayStateDidChange(to: .minimized)
        case .maximized: owner?.displayStateDidChange(to: .maximized)
        case .restored: owner?.displayStateDidChange(to: .normal)
        case .enteredFullScreen: owner?.fullScreenDidChange(to: true)
        case .exitedFullScreen: owner?.fullScreenDidChange(to: false)
        case .focused: owner?.focusGained()
        case .unfocused:
            hideFromStatusItem()
            owner?.didLoseFocus()
        case .mouseEntered: owner?.mouseDidEnter()
        case .mouseLeft: owner?.mouseDidLeave()
        case .menuItemChosen: menuItemChosen(event.item)
        case .hotkeyPressed: owner?.resolvedHotkeys.hotkey(event.item)?.action()
        case .destroyed: break
        }
    }

    // MARK: Menu bar

    /// Replaces or clears the window's own menu bar.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        ownMenuBar = bar
        showMenuBar()
    }

    /// Displays the window's own menu bar, the application menu bar (if this window hosts it), or removes it.
    func showMenuBar() {
        let bar = ownMenuBar ?? owner.flatMap { Desktop.shared.platform.menuBar.bar(in: $0) }
        shownMenuBar = bar
        let menus = bar?.menus ?? []
        guard menus != shownMenus, let layerWindow else {
            return
        }
        shownMenus = menus
        let memory = LayerMemory()
        let items = ResolvedMenuItem.layerItems(menus, canClose: canClose, memory: memory)
        // WindowsLayer copies the menu items and their strings before returning.
        withExtendedLifetime(memory) {
            items.withUnsafeBufferPointer { WLWindowSetMenuBar(layerWindow, $0.baseAddress, $0.count) }
        }
    }

    /// Executes the action for menu item `id` if it is still present in the active menu bar and enabled.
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
        guard let layerWindow else {
            return
        }
        // WindowsLayer copies the hotkeys before returning.
        hotkeys.hotkeys.compactMap(WLHotkey.init).withUnsafeBufferPointer {
            WLWindowSetHotkeys(layerWindow, $0.baseAddress, $0.count)
        }
    }

    // MARK: Window

    /// Content area size in points.
    var contentSize: Size {
        Size(geometry.contentSize)
    }

    /// Top-left corner of the outer frame in points, relative to the primary screen.
    var position: Point {
        frame.origin
    }

    /// Outer window frame (including title bar and borders, or the restored frame if minimized) in points.
    var frame: Rect {
        Rect(geometry.frame)
    }

    /// Monitor work area (excluding the taskbar) in points, relative to the primary screen.
    var screenArea: Rect {
        Rect(geometry.screenArea)
    }

    /// Re-applies the window shape (no-op on Windows, where custom window shapes are not yet supported).
    func updateShape() {
    }

    /// Updates the title bar text.
    func setTitle(_ title: String) {
        if let layerWindow {
            title.withUTF16Text { WLWindowSetTitle(layerWindow, $0) }
        }
    }

    /// Resizes the content area while keeping the window's top-left corner fixed.
    func setContentSize(_ size: Size) {
        if let layerWindow {
            WLWindowSetContentSize(layerWindow, WLSize(size))
        }
    }

    /// Moves the window's top-left outer frame corner to `position`.
    func setPosition(_ position: Point) {
        if let layerWindow {
            WLWindowSetPosition(layerWindow, WLPoint(position))
        }
    }

    /// Shows and activates the window (or positions and activates it beside the tray icon for a status item window).
    func show() {
        isShown = true
        if let statusItem = owner?.statusItem {
            showBeside(statusItem)
            return
        }
        if let layerWindow {
            WLWindowShow(layerWindow)
        }
    }

    /// Restores (if minimized), shows, and activates the window, bringing the app to the foreground if allowed.
    func activate() {
        isShown = true
        if let statusItem = owner?.statusItem {
            showBeside(statusItem)
            return
        }
        if let layerWindow {
            WLWindowActivate(layerWindow)
        }
    }

    /// Positions and activates a status item's popup window beside its tray icon so it takes keyboard focus and
    /// auto-hides on focus loss.
    private func showBeside(_ statusItem: StatusItem) {
        guard let layerWindow else {
            return
        }
        statusItem.native?.place(layerWindow)
        WLWindowActivate(layerWindow)
    }

    /// Hides a status item's popup window when it loses focus and notifies the tray item to debounce an immediate
    /// re-open click.
    private func hideFromStatusItem() {
        guard let owner, let statusItem = owner.statusItem, isShown else {
            return
        }
        owner.hide()
        statusItem.native?.windowDidHideOnLosingFocus()
    }

    /// Hides the window without closing it.
    func hide() {
        isShown = false
        if let layerWindow {
            WLWindowHide(layerWindow)
        }
    }

    /// Minimizes the window if it has a minimize button.
    func minimize() {
        if let layerWindow {
            WLWindowMinimize(layerWindow)
        }
    }

    /// Maximizes the window if it has a maximize button (which requires a resizable frame).
    func maximize() {
        if let layerWindow {
            WLWindowMaximize(layerWindow)
        }
    }

    /// Restores a minimized, full-screen or maximized window to its previous state.
    func restore() {
        if let layerWindow {
            WLWindowRestore(layerWindow)
        }
    }

    /// Makes the window cover its monitor if it is resizable.
    func enterFullScreen() {
        if let layerWindow {
            WLWindowEnterFullScreen(layerWindow)
        }
    }

    /// Takes the window out of full screen.
    func exitFullScreen() {
        if let layerWindow {
            WLWindowExitFullScreen(layerWindow)
        }
    }

    /// Requests user attention by flashing the taskbar button (and title bar for `.critical`). Has no effect while the
    /// window is active.
    ///
    /// Owned windows flash their root owner's taskbar button. Flashing ends automatically when the window is activated
    /// or closed.
    func requestAttention(_ request: AttentionRequest) {
        if let layerWindow {
            WLWindowRequestAttention(layerWindow, request == .critical ? .critical : .informational)
        }
    }

    /// Cancels any active attention request for this window.
    func cancelAttentionRequest() {
        if let layerWindow {
            WLWindowRequestAttention(layerWindow, .none)
        }
    }

    /// Detaches overlays (preserving their hosts for reuse) and destroys the webview and `WLWindow`.
    func tearDown() {
        isShown = false
        removeOverlays { _ in true }
        webView.tearDown()
        destroyLayerWindow()
    }

    // MARK: Overlays

    /// Attaches `overlay` on top of the webview and existing overlays (or moves it to the top if already attached).
    func addOverlay(_ overlay: Win32Overlay) {
        guard let layerWindow else {
            return
        }
        forgetOverlay(overlay)
        overlays.append(overlay)
        overlay.add(to: self, layerWindow: layerWindow)
    }

    /// Detaches overlays matching `shouldBeRemoved` (evaluated bottom-to-top).
    func removeOverlays(where shouldBeRemoved: (Win32Overlay) -> Bool) {
        for overlay in overlays where shouldBeRemoved(overlay) {
            forgetOverlay(overlay)
            overlay.remove()
        }
    }

    /// Removes `overlay` from ``overlays`` without detaching its `WLOverlay` (used when transferring to another
    /// window).
    func forgetOverlay(_ overlay: Win32Overlay) {
        overlays.removeAll { $0 === overlay }
    }

    // MARK: Page

    /// Loads `page` in the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Hides the webview below `0.5` and shows it from `0.5` up, because WebView2 renders in a separate child HWND
    /// that does not support partial opacity.
    func setWebViewOpacity(_ opacity: Double) {
        webView.setHidden(opacity < 0.5)
    }

    /// Measures the content size that best fits the page within the screen work area and `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        let available = Size(geometry.largestContentSize)
        webView.measurePage(
            minimum: minimum,
            maximum: Window.clamp(available, minimum: nil, maximum: largest),
            completion: completion
        )
    }

    /// Handles a drag or double-click on a `data-be-drag` region; requires an active physical mouse press inside this
    /// window so scripts cannot initiate drags arbitrarily.
    func dragRegionPressed(clicks: Int) {
        if let layerWindow {
            WLWindowPressTitleBar(layerWindow, Int32(clamping: clicks))
        }
    }
}

// MARK: - WindowContext

/// Retained callback context linking a `WLWindow` to its ``NativeWindow``.
private final class WindowContext: @unchecked Sendable {
    /// Target native window, if still alive.
    @MainActor weak var window: NativeWindow?
}

/// C callback invoked on the windows thread to forward window events to the main actor.
private func receiveWindowEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLWindowEvent>) {
    let event = event.pointee
    let reference = Unmanaged<WindowContext>.fromOpaque(context)
    if event.kind == .destroyed {
        reference.release()
        return
    }
    let context = reference.takeUnretainedValue()
    onMainActor {
        // Ignore events arriving after `tearDown()` cleared `layerWindow`.
        if let window = context.window, window.layerWindow != nil {
            window.receive(event)
        }
    }
}
