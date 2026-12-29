import AppKit

// MARK: - NativeWindow

/// The AppKit window of an attached ``Window``, which shows its ``AppleWebView``.
///
/// It turns AppKit's window events into the window's events, and passes page operations to the webview.
///
/// A ``StatusItem``'s window shows the webview in an `NSPopover` under the item's icon instead. Its `NSWindow` is then
/// never shown, so that the title, the position and the other settings of a window change nothing that can be seen, and
/// the content size is the popover's.
@MainActor
final class NativeWindow: NSObject {
    /// The window this native window belongs to.
    private weak var owner: Window?
    /// AppKit's window: a ``ContentWindow`` or a ``ContentPanel``.
    let window: NSWindow
    /// The webview that shows the page.
    let webView: AppleWebView
    /// The last display state reported to the owner.
    private var displayState = WindowDisplayState.normal
    /// The last size reported to the owner.
    private var reportedSize: Size
    /// The last position reported to the owner.
    private var reportedPosition: Point
    /// Whether the window was shown and not hidden since.
    private(set) var isShown = false
    /// Whether the owner was told that the mouse is in the content area, and not that it left.
    private var isMouseInside = false
    /// The window's own menu bar, shown while it's the main window, or `nil` if it has none.
    private(set) var menuBar: MenuBarRenderer?
    /// The identifier of the window's last request for the user's attention, which AppKit may have ended since, or
    /// `nil` if it was cancelled.
    private var attentionRequest: Int?
    /// The view that holds the page: the window's content view, or the popover's.
    private let contentView: NSView
    /// The view that holds the webview and, above it, the overlays: the content view, or inside it, under the view that
    /// the window's shape cuts and the visual effect, if it has them.
    private let pageContainer: PageContainerView
    /// Popover presenting a status item's window, or `nil` for a regular window.
    private let popover: NSPopover?
    /// Notification observers tracking keyboard focus while the popover is open.
    private var popoverFocusObservers: [NSObjectProtocol] = []
    /// Custom window shape controller for frameless regular windows, or `nil`.
    let shaper: WindowShaper?
    /// Ensures the warning about custom shapes on framed or status-item windows is logged only once.
    private var hasReportedShapeOfFramedWindow = false
    /// Whether the window is going into full screen, which `styleMask` says only once it's there, so that it's made a
    /// rectangle before the transition.
    private var isEnteringFullScreen = false
    /// Whether the window is leaving full screen.
    private var isExitingFullScreen = false
    /// Whether the window must be in full screen once the current transition or deminiaturisation ends, or `nil` if
    /// nothing was asked meanwhile. AppKit ignores `toggleFullScreen(_:)` during them.
    private var pendingFullScreen: Bool?

    /// Creates the hidden native window and webview for `owner` with the given content size, macOS settings, and menu
    /// bar, optionally sharing the web process with `peer`, and positions it via `place`.
    init(
        owner: Window,
        size: Size,
        configuration: WindowConfiguration,
        menuBar: ResolvedMenuBar?,
        sharingWebProcessWith peer: NativeWindow?,
        place: (NativeWindow) -> Point
    ) {
        // Before run(), nothing else may have created it, and AppKit needs it.
        _ = NSApplication.shared
        self.owner = owner
        let settings = configuration.appKit
        webView = AppleWebView(
            owner: owner,
            size: size,
            drawsBackground: settings.webViewDrawsBackground,
            isInspectable: settings.webViewIsInspectable,
            acceptsFileDrops: settings.webViewAcceptsFileDrops,
            concealsUntilDrawn: settings.webViewDrawsBackground,
            acceptsFirstMouse: settings.acceptsFirstMouse,
            sharingProcessWith: peer?.webView
        )
        let windowClass: NSWindow.Type = settings.kind == .panel ? ContentPanel.self : ContentWindow.self
        window = windowClass.init(
            contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
            styleMask: Self.styleMask(of: settings, in: owner),
            backing: .buffered,
            defer: true
        )
        reportedSize = size
        reportedPosition = Point(x: 0, y: 0)
        pageContainer = PageContainerView(page: webView.webView)
        let content = Self.contentView(showing: pageContainer, with: settings, in: owner)
        if owner.statusItem == nil, !settings.styleMask.contains(.titled) {
            let view = ShapedContentView(content: content)
            contentView = view
            shaper = WindowShaper(
                window: window,
                view: view,
                effectView: content as? NSVisualEffectView,
                ownerName: String(describing: type(of: owner))
            )
        }
        else {
            contentView = content
            shaper = nil
        }
        popover = owner.statusItem == nil ? nil : NSPopover()
        self.menuBar = menuBar.map { bar in
            let renderer = MenuBarRenderer()
            renderer.update(bar)
            return renderer
        }
        super.init()

        window.isReleasedWhenClosed = false
        window.title = owner.title
        if let popover {
            let controller = NSViewController()
            controller.view = contentView
            popover.contentViewController = controller
            popover.contentSize = NSSize(width: size.width, height: size.height)
            popover.behavior = .transient
            popover.delegate = self
            window.isExcludedFromWindowsMenu = true
        }
        else {
            window.contentView = contentView
        }
        window.level = settings.level == .floating ? .floating : .normal
        window.hidesOnDeactivate = settings.hidesOnDeactivate
        window.isOpaque = settings.isOpaque
        switch settings.backgroundColor {
        case .standard:
            break
        case .clear:
            window.backgroundColor = .clear
        case let .color(color):
            let channels = color.channelsDouble
            window.backgroundColor = NSColor(
                srgbRed: channels.red,
                green: channels.green,
                blue: channels.blue,
                alpha: 1
            )
        }
        window.hasShadow = settings.hasShadow
        setMinimumSize(settings.contentMinSize)
        setMaximumSize(settings.contentMaxSize)
        setPosition(place(self))
        reportedSize = contentSize
        reportedPosition = self.position

        webView.openExternally = { url in
            NSWorkspace.shared.open(url)
        }
        shaper?.mouseLeftShape = { [weak self] in
            self?.updateMouse(isInside: false)
        }
        window.delegate = self
        // Tracking area stays synchronised with the content view bounds and fires in inactive windows too.
        contentView.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    // MARK: Window

    var contentSize: Size {
        if let popover {
            return Size(width: popover.contentSize.width, height: popover.contentSize.height)
        }
        let size = window.contentRect(forFrameRect: window.frame).size
        return Size(width: size.width, height: size.height)
    }

    /// Top-left corner of the window frame in screen coordinates (measured from the top-left of the main screen).
    var position: Point {
        .init(x: shownWindow.frame.minX, y: mainScreenTop - shownWindow.frame.maxY)
    }

    /// Window frame including title bar, measured from the top-left corner of the main screen.
    var frame: Rect {
        Rect(origin: position, size: Size(width: shownWindow.frame.width, height: shownWindow.frame.height))
    }

    /// The AppKit window displaying the page (the popover window when shown inside a popover, or ``window``).
    private var shownWindow: NSWindow {
        popover?.isShown == true ? contentView.window ?? window : window
    }

    /// Visible work area of the window's screen (or main screen), excluding the menu bar and Dock, measured from the
    /// top-left of the main screen.
    var screenArea: Rect {
        let visible = (shownWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        return Rect(
            origin: Point(x: visible.minX, y: mainScreenTop - visible.maxY),
            size: Size(width: visible.width, height: visible.height)
        )
    }

    /// Maximum Y of the primary screen in AppKit bottom-left coordinates, used for top-left Y conversion.
    private var mainScreenTop: Double {
        .init(NSScreen.screens.first?.frame.maxY ?? 0)
    }

    /// Sets the window title bar text.
    func setTitle(_ title: String) {
        window.title = title
    }

    /// Updates (or clears when `nil`) the window's custom menu bar, refreshing the main menu bar if this window is
    /// main.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        let platform = Desktop.shared.platform
        let wasShown = menuBar.map { platform.shownMenuBar === $0 } ?? false
        if let bar {
            let renderer = menuBar ?? MenuBarRenderer()
            renderer.update(bar)
            menuBar = renderer
        }
        else {
            menuBar = nil
        }
        if wasShown || NSApp.mainWindow === window {
            platform.showMenuBar(of: window)
        }
    }

    /// Does nothing: the webview asks its window for the hotkeys at each key press.
    func setHotkeys(_ hotkeys: ResolvedHotkeys) {
    }

    /// Resizes the window's content area while keeping its top-left corner anchored.
    func setContentSize(_ size: Size) {
        if let popover {
            popover.contentSize = NSSize(width: size.width, height: size.height)
            return
        }
        guard !isInFullScreen else {
            return
        }
        window.setContentSize(NSSize(width: size.width, height: size.height))
    }

    /// Sets the minimum content area size (`nil` removes the minimum constraint).
    private func setMinimumSize(_ size: Size?) {
        window.contentMinSize = NSSize(width: size?.width ?? 0, height: size?.height ?? 0)
    }

    /// Sets the maximum content area size (`nil` removes the maximum constraint).
    private func setMaximumSize(_ size: Size?) {
        let unlimited = CGFloat.greatestFiniteMagnitude
        window.contentMaxSize = NSSize(width: size?.width ?? unlimited, height: size?.height ?? unlimited)
    }

    /// Maps `settings` to an AppKit `NSWindow.StyleMask`. Applying utility or HUD styles to non-panel windows logs a
    /// programming error and omits those flags.
    private static func styleMask(of settings: AppKitWindowConfiguration, in owner: Window) -> NSWindow.StyleMask {
        let pairs: [(AppKitWindowConfiguration.StyleMask, NSWindow.StyleMask)] = [
            (.titled, .titled),
            (.closable, .closable),
            (.miniaturizable, .miniaturizable),
            (.resizable, .resizable),
        ]
        var mask: NSWindow.StyleMask = []
        for (setting, native) in pairs where settings.styleMask.contains(setting) {
            mask.insert(native)
        }
        let panelOnly: [(AppKitWindowConfiguration.StyleMask, NSWindow.StyleMask, String)] = [
            (.utilityWindow, .utilityWindow, "utilityWindow"),
            (.hudWindow, .hudWindow, "hudWindow"),
        ]
        for (setting, native, name) in panelOnly where settings.styleMask.contains(setting) {
            if settings.kind == .panel {
                mask.insert(native)
            }
            else {
                programmingError(
                    "\(type(of: owner)) has .\(name) in its configuration's appKit.styleMask, which only a .panel can have"
                )
            }
        }
        return mask
    }

    /// Builds the root content view: either `page` directly, or wrapped inside an `NSVisualEffectView`. Configuring a
    /// visual effect while `webViewDrawsBackground` is enabled logs a programming error because the opaque page hides
    /// the effect.
    private static func contentView(
        showing page: PageContainerView,
        with settings: AppKitWindowConfiguration,
        in owner: Window
    ) -> NSView {
        guard let effect = settings.visualEffect else {
            return page
        }
        if settings.webViewDrawsBackground {
            programmingError(
                "\(type(of: owner)) has a visualEffect in its configuration's appKit settings, but the page covers it: "
                    + "set webViewDrawsBackground to false"
            )
        }
        let view = NSVisualEffectView(frame: page.frame)
        view.material = effect.material.native
        view.blendingMode = effect.blendingMode == .behindWindow ? .behindWindow : .withinWindow
        view.state = effect.state.native
        page.frame = view.bounds
        page.autoresizingMask = [.width, .height]
        view.addSubview(page)
        return view
    }

    /// Moves the window's top-left frame corner to `position` (ignored for status item popovers).
    func setPosition(_ position: Point) {
        guard popover == nil, !isInFullScreen else {
            return
        }
        window.setFrameTopLeftPoint(NSPoint(x: position.x, y: mainScreenTop - position.y))
    }

    /// Displays the window and makes it key (or presents the popover below its status item button).
    func show() {
        if let popover {
            showPopover(popover)
            return
        }
        isShown = true
        window.makeKeyAndOrderFront(nil)
        webView.windowDidShow()
    }

    /// Displays the status item popover, activates the application so the web page can receive keyboard focus, and
    /// observes popover key window notifications.
    private func showPopover(_ popover: NSPopover) {
        guard let button = owner?.statusItem?.native?.button else {
            return
        }
        isShown = true
        if !popover.isShown {
            // Clicking the status item does not automatically activate the application.
            NSApp.requestActivation(overOtherApplications: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            button.highlight(true)
            if let popoverWindow = contentView.window {
                observeFocus(of: popoverWindow)
            }
        }
        contentView.window?.makeKey()
        webView.windowDidShow()
    }

    /// Subscribes to key window notifications on the popover's window until the popover closes.
    private func observeFocus(of popoverWindow: NSWindow) {
        removePopoverFocusObservers()
        let center = NotificationCenter.default
        popoverFocusObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: popoverWindow, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.owner?.focusGained()
                }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: popoverWindow, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.owner?.didLoseFocus()
                }
            },
        ]
    }

    /// Unregisters popover focus notification observers.
    private func removePopoverFocusObservers() {
        for observer in popoverFocusObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        popoverFocusObservers = []
    }

    /// Shows and deminiaturises the window, makes it key, and requests application activation.
    func activate() {
        guard popover == nil else {
            show()
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        show()
        NSApp.requestActivation(overOtherApplications: false)
    }

    /// Hides the window (or closes the popover) without destroying it.
    func hide() {
        isShown = false
        if let popover {
            // Closing via performClose(_:) notifies the delegate just like user dismissal.
            popover.performClose(nil)
            return
        }
        window.orderOut(nil)
    }

    /// Minimises the window into the Dock if miniaturisable (no-op for popovers).
    func minimize() {
        guard popover == nil, window.styleMask.contains(.miniaturizable), !window.isMiniaturized else {
            return
        }
        window.miniaturize(nil)
    }

    /// Zooms the window to fill the available screen (up to its maximum content size), deminiaturising first if needed.
    /// Does nothing if already maximised or non-resizable.
    func maximize() {
        guard popover == nil, window.styleMask.contains(.resizable) else {
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if !isMaximized, !window.isZoomed {
            window.zoom(nil)
        }
    }

    /// Deminiaturises, exits full screen, or unzooms a maximised window back to its normal frame.
    func restore() {
        guard popover == nil else {
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        else if isInFullScreen {
            exitFullScreen()
        }
        else if isMaximized, window.isZoomed {
            window.zoom(nil)
        }
    }

    /// Whether the window is in full screen, or on its way in or out.
    private var isInFullScreen: Bool {
        isEnteringFullScreen || isExitingFullScreen || window.styleMask.contains(.fullScreen)
    }

    /// Takes the window into full screen, deminiaturising it first if needed. Does nothing if non-resizable.
    func enterFullScreen() {
        guard popover == nil, window.styleMask.contains(.resizable) else {
            return
        }
        setFullScreen(true)
    }

    /// Takes the window out of full screen.
    func exitFullScreen() {
        guard popover == nil else {
            return
        }
        setFullScreen(false)
    }

    /// Takes the window into or out of full screen, now or when the transition or the deminiaturisation under way ends.
    private func setFullScreen(_ isFullScreen: Bool) {
        if isEnteringFullScreen || isExitingFullScreen {
            pendingFullScreen = isFullScreen
            return
        }
        guard window.styleMask.contains(.fullScreen) != isFullScreen else {
            return
        }
        if window.isMiniaturized {
            pendingFullScreen = isFullScreen
            window.deminiaturize(nil)
            return
        }
        if isFullScreen {
            // AppKit gives it by itself only to windows with a title bar.
            window.collectionBehavior.remove([.fullScreenAuxiliary, .fullScreenNone])
            window.collectionBehavior.insert(.fullScreenPrimary)
        }
        window.toggleFullScreen(nil)
    }

    /// Does what was asked of full screen during the transition or deminiaturisation that ended.
    private func applyPendingFullScreen() {
        guard let isFullScreen = pendingFullScreen else {
            return
        }
        pendingFullScreen = nil
        // The owner may have closed or hidden the window when it was told that the transition ended.
        if isShown {
            setFullScreen(isFullScreen)
        }
    }

    /// Bounces the application's Dock icon (`requestUserAttention`), replacing any prior request (ignored by AppKit
    /// when already active).
    func requestAttention(_ request: AttentionRequest) {
        cancelAttentionRequest()
        attentionRequest = NSApp.requestUserAttention(request == .critical ? .criticalRequest : .informationalRequest)
    }

    /// Cancels the active Dock user-attention request, if still pending.
    func cancelAttentionRequest() {
        if let attentionRequest {
            NSApp.cancelUserAttentionRequest(attentionRequest)
            self.attentionRequest = nil
        }
    }

    /// Tears down the native window, webview, shaper, and popover after detaching overlays (leaving them without a
    /// superview). The window cannot be used afterwards.
    func tearDown() {
        isShown = false
        cancelAttentionRequest()
        shaper?.tearDown()
        removeOverlays { _ in true }
        webView.tearDown()
        // Tracking areas hold only a weak/unretained reference to their owner.
        for area in contentView.trackingAreas where area.owner === self {
            contentView.removeTrackingArea(area)
        }
        if let popover {
            removePopoverFocusObservers()
            popover.delegate = nil
            popover.close()
            popover.contentViewController = nil
            owner?.statusItem?.native?.windowDidClose()
        }
        window.delegate = nil
        window.close()
        window.contentView = nil
        if let menuBar, Desktop.shared.platform.shownMenuBar === menuBar {
            // Once cleared as delegate, another main window may take over the menu bar.
            Desktop.shared.platform.showMenuBar(of: NSApp.mainWindow)
        }
        menuBar = nil
    }

    // MARK: Overlays

    /// Displays `view` above the web page and existing overlays, or brings it to the front if already attached.
    func addOverlay(_ view: NSView) {
        pageContainer.addSubview(view)
    }

    /// Removes overlay views matching `shouldBeRemoved`, evaluated bottom-to-top (never passing the webview).
    func removeOverlays(where shouldBeRemoved: (NSView) -> Bool) {
        for view in pageContainer.overlays where shouldBeRemoved(view) {
            view.removeFromSuperview()
        }
    }

    // MARK: Shape

    /// Queries the owning window's shape at the current content size and updates the window mask.
    ///
    /// Full-screen windows revert to `.rectangle` without querying the owner. Windows with a title bar or status-item
    /// popovers cannot be shaped; returning anything other than `.rectangle` logs a programming error once.
    func updateShape() {
        guard let owner else {
            return
        }
        guard let shaper else {
            if owner.readShape(for: contentSize) != .rectangle, !hasReportedShapeOfFramedWindow {
                hasReportedShapeOfFramedWindow = true
                let reason = popover == nil ? "has a title bar" : "is a status item's"
                programmingError(
                    "\(type(of: owner)).shape(for:) returned a shape other than .rectangle, but the window \(reason): "
                        + "only a window without a frame can have one, so it stays rectangular"
                )
            }
            return
        }
        let size = contentSize
        if isEnteringFullScreen || window.styleMask.contains(.fullScreen) {
            shaper.apply(.rectangle, size: size)
        }
        else {
            shaper.apply(owner.readShape(for: size), size: size)
        }
    }

    /// Updates the shape after the window's size or full-screen state changed, if the window is of those that can have
    /// one.
    private func updateShapeIfShapeable() {
        if shaper != nil {
            updateShape()
        }
    }

    // MARK: Page

    /// Loads `page` into the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Sets the webview opacity (`0` to `1`).
    func setWebViewOpacity(_ opacity: Double) {
        webView.setOpacity(opacity)
    }

    /// Measures a content size fitting the loaded page, clamped to the visible screen area and `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let content = window.contentRect(forFrameRect: screen).size
        let available = Size(width: content.width, height: content.height)
        webView.measurePage(
            minimum: minimum,
            maximum: Window.clamp(available, minimum: nil, maximum: largest),
            completion: completion
        )
    }

    // MARK: Drag regions

    /// Begins a window drag (single click) or title-bar double-click action triggered by a genuine mouse event in this
    /// window.
    func dragRegionPressed(clicks: Int) {
        guard let event = NSApp.currentEvent, event.window === window else {
            return
        }
        switch clicks {
        case 1:
            let isPressed = event.type == .leftMouseDown || event.type == .leftMouseDragged
            if isPressed, NSEvent.pressedMouseButtons & 1 != 0 {
                window.performDrag(with: event)
            }
        case 2:
            let isClick = event.type == .leftMouseDown || event.type == .leftMouseUp
            if isClick, event.clickCount == 2 {
                doubleClickTitleBar()
            }
        default:
            break
        }
    }

    /// Zooms the window, as double-clicking a title bar does by default, if the user can resize it.
    ///
    /// The user's choice in System Settings, `AppleActionOnDoubleClick`, is a setting of the system, which only
    /// `UserDefaults` reads, and Apple's reasons for `UserDefaults` in a privacy manifest cover only the application's
    /// own information, so a drag region always zooms.
    private func doubleClickTitleBar() {
        if window.styleMask.contains(.resizable) {
            window.zoom(nil)
        }
    }

    // MARK: Mouse

    /// Updates pointer containment on mouse entry (taking window shape into account).
    @objc(mouseEntered:)
    func mouseEntered(with event: NSEvent) {
        updateMouse(isInside: isOverShape(event))
    }

    /// Updates pointer containment on mouse movement (handling windows that appear beneath the cursor without firing
    /// `mouseEntered:`).
    @objc(mouseMoved:)
    func mouseMoved(with event: NSEvent) {
        updateMouse(isInside: isOverShape(event))
    }

    /// Whether `event` lies inside the window's active shape (or anywhere in the content area when unshaped).
    private func isOverShape(_ event: NSEvent) -> Bool {
        guard let shaper, shaper.isShaped else {
            return true
        }
        return shaper.covers(windowLocation: event.locationInWindow)
    }

    /// Marks the pointer as outside the content area on mouse exit.
    @objc(mouseExited:)
    func mouseExited(with event: NSEvent) {
        updateMouse(isInside: false)
    }

    /// Fires `mouseDidEnter()` or `mouseDidLeave()` on the owner when pointer containment changes.
    private func updateMouse(isInside: Bool) {
        guard isInside != isMouseInside else {
            return
        }
        isMouseInside = isInside
        if isInside {
            owner?.mouseDidEnter()
        }
        else {
            owner?.mouseDidLeave()
        }
    }

    // MARK: Display state

    /// Whether the window counts as maximised (either full screen or covering more than 90% of the visible screen
    /// area).
    private var isMaximized: Bool {
        if window.styleMask.contains(.fullScreen) {
            return true
        }
        guard let screen = window.screen else {
            return false
        }
        let available = screen.visibleFrame
        return window.frame.width * window.frame.height > 0.9 * available.width * available.height
    }

    /// Emits display-state transitions between `.normal` and `.maximized` when not minimised.
    private func updateMaximized() {
        guard displayState != .minimized else {
            return
        }
        let maximized = isMaximized
        if maximized, displayState == .normal {
            displayState = .maximized
            owner?.displayStateDidChange(to: .maximized)
        }
        else if !maximized, displayState == .maximized {
            displayState = .normal
            owner?.displayStateDidChange(to: .normal)
        }
    }
}

// MARK: - NSPopoverDelegate

extension NativeWindow: NSPopoverDelegate {
    /// Records popover closure (via external click or `hide()`), unhighlights the status item icon, and tells the item
    /// that its window hid, which closes the window if the item doesn't keep it loaded.
    func popoverDidClose(_ notification: Notification) {
        isShown = false
        removePopoverFocusObservers()
        guard let owner, let statusItem = owner.statusItem else {
            return
        }
        statusItem.native?.windowDidClose()
        statusItem.windowDidHide(owner)
    }
}

// MARK: - NSWindowDelegate

extension NativeWindow: NSWindowDelegate {
    /// Defers close requests to the owning ``Window`` instead of closing synchronously.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        owner?.requestClose()
        return false
    }

    /// Reapplies the window shape mask, notifies the owner of size changes, and updates maximised state outside live
    /// resizes.
    func windowDidResize(_ notification: Notification) {
        updateShapeIfShapeable()
        let size = contentSize
        if size != reportedSize {
            reportedSize = size
            owner?.didResize(to: size)
        }
        if !window.inLiveResize {
            updateMaximized()
        }
    }

    /// Updates maximised state after an interactive resize ends.
    func windowDidEndLiveResize(_ notification: Notification) {
        updateMaximized()
    }

    /// Notifies the owner when the window position changes.
    func windowDidMove(_ notification: Notification) {
        let position = position
        if position != reportedPosition {
            reportedPosition = position
            owner?.didMove(to: position)
        }
    }

    /// Re-evaluates maximised state when the window moves to a different screen.
    func windowDidChangeScreen(_ notification: Notification) {
        updateMaximized()
    }

    /// Resets the window shape to rectangular before entering full screen.
    func windowWillEnterFullScreen(_ notification: Notification) {
        isEnteringFullScreen = true
        updateShapeIfShapeable()
    }

    /// Gives the window its shape back when it couldn't go into full screen.
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isEnteringFullScreen = false
        pendingFullScreen = nil
        updateShapeIfShapeable()
    }

    /// Re-evaluates shape and maximised state upon entering full screen, and notifies the owner.
    func windowDidEnterFullScreen(_ notification: Notification) {
        isEnteringFullScreen = false
        updateShapeIfShapeable()
        updateMaximized()
        owner?.fullScreenDidChange(to: true)
        applyPendingFullScreen()
    }

    /// Records that the window is leaving full screen.
    func windowWillExitFullScreen(_ notification: Notification) {
        isExitingFullScreen = true
    }

    /// Records that the window stayed in full screen.
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        isExitingFullScreen = false
        pendingFullScreen = nil
    }

    /// Restores the window shape, updates maximised state after exiting full screen, and notifies the owner.
    func windowDidExitFullScreen(_ notification: Notification) {
        isExitingFullScreen = false
        updateShapeIfShapeable()
        updateMaximized()
        owner?.fullScreenDidChange(to: false)
        applyPendingFullScreen()
    }

    /// Notifies the owner that the window was minimised.
    func windowDidMiniaturize(_ notification: Notification) {
        displayState = .minimized
        owner?.displayStateDidChange(to: .minimized)
    }

    /// Notifies the owner when the window returns from the Dock as maximised or normal.
    func windowDidDeminiaturize(_ notification: Notification) {
        displayState = isMaximized ? .maximized : .normal
        owner?.displayStateDidChange(to: displayState)
        applyPendingFullScreen()
    }

    /// Clears mouse-inside state when the window becomes completely occluded (AppKit may omit exit events).
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if !window.occlusionState.contains(.visible) {
            updateMouse(isInside: false)
        }
    }

    /// Switches the global menu bar to this window's menu bar (or the application menu bar if it lacks one).
    func windowDidBecomeMain(_ notification: Notification) {
        Desktop.shared.platform.showMenuBar(of: window)
    }

    /// Restores the application menu bar when this window resigns main status.
    func windowDidResignMain(_ notification: Notification) {
        Desktop.shared.platform.showMenuBar(of: nil)
    }

    /// Notifies the owner when the window becomes key.
    func windowDidBecomeKey(_ notification: Notification) {
        owner?.focusGained()
    }

    /// Notifies the owner when the window resigns key status.
    func windowDidResignKey(_ notification: Notification) {
        owner?.didLoseFocus()
    }
}
