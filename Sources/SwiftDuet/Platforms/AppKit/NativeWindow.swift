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
    /// The popover that shows the page, for a status item's window, or `nil` for a window of its own.
    private let popover: NSPopover?
    /// The observers of the keyboard focus of the popover's window, while the popover is shown.
    private var popoverFocusObservers: [NSObjectProtocol] = []
    /// What cuts the window to its owner's shape, for a window without a frame that isn't a status item's, or `nil`.
    let shaper: WindowShaper?
    /// Whether the owner was told that a window with a frame, or a status item's, can't have a shape, so that it's told
    /// once.
    private var hasReportedShapeOfFramedWindow = false
    /// Whether the window is going into full screen, which `styleMask` says only once it's there, so that it's made a
    /// rectangle before the transition.
    private var isEnteringFullScreen = false

    /// Creates the hidden native window and webview for `owner`, with the given content size, the configuration's macOS
    /// settings and its own menu bar, with a page that shares the web process of `peer`'s if it's given and WebKit can,
    /// and moves it where `place` says, given the new native window.
    init(
        owner: Window,
        size: Size,
        configuration: WindowConfiguration,
        menuBar: ResolvedMenuBar?,
        sharingWebProcessWith peer: NativeWindow?,
        place: (NativeWindow) -> Point
    ) {
        self.owner = owner
        let settings = configuration.appKit
        webView = AppleWebView(
            owner: owner,
            size: size,
            drawsBackground: settings.webViewDrawsBackground,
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
        if settings.backgroundColor == .clear {
            window.backgroundColor = .clear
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
        // The area lives and is resized with the content view. It's active in every window, unlike WebKit's own.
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

    /// The top-left corner of the frame, measured from the top-left corner of the main screen.
    var position: Point {
        .init(x: shownWindow.frame.minX, y: mainScreenTop - shownWindow.frame.maxY)
    }

    /// The window's frame, including its title bar, measured from the top-left corner of the main screen.
    var frame: Rect {
        Rect(origin: position, size: Size(width: shownWindow.frame.width, height: shownWindow.frame.height))
    }

    /// The window that shows the page: the popover's while it's shown, or else the window.
    private var shownWindow: NSWindow {
        popover?.isShown == true ? contentView.window ?? window : window
    }

    /// The visible area of the window's screen, or of the main screen, without the menu bar and the Dock, measured from
    /// the top-left corner of the main screen.
    var screenArea: Rect {
        let visible = (shownWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        return Rect(
            origin: Point(x: visible.minX, y: mainScreenTop - visible.maxY),
            size: Size(width: visible.width, height: visible.height)
        )
    }

    /// AppKit measures from the bottom-left corner of the main screen, with y going up.
    private var mainScreenTop: Double {
        .init(NSScreen.screens.first?.frame.maxY ?? 0)
    }

    /// Sets the title bar's text.
    func setTitle(_ title: String) {
        window.title = title
    }

    /// Changes the window's own menu bar, or removes it for `nil`, and shows it if the window is the main one.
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

    /// Resizes the window's content area, keeping its top-left corner in place.
    func setContentSize(_ size: Size) {
        if let popover {
            popover.contentSize = NSSize(width: size.width, height: size.height)
            return
        }
        window.setContentSize(NSSize(width: size.width, height: size.height))
    }

    /// Sets the smallest size of the content area; `nil` removes the minimum.
    private func setMinimumSize(_ size: Size?) {
        window.contentMinSize = NSSize(width: size?.width ?? 0, height: size?.height ?? 0)
    }

    /// Sets the largest size of the content area; `nil` removes the maximum.
    private func setMaximumSize(_ size: Size?) {
        let unlimited = CGFloat.greatestFiniteMagnitude
        window.contentMaxSize = NSSize(width: size?.width ?? unlimited, height: size?.height ?? unlimited)
    }

    /// AppKit's style mask for `settings`. A utility or HUD title bar on a window that isn't a panel is a programming
    /// error, and is left out.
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

    /// The window's content view: the page's container alone, or the container on top of a visual effect. A visual
    /// effect under a webview that draws its background would never be seen; that's a programming error.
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

    /// Moves the window's top-left corner, including its frame, to `position`.
    func setPosition(_ position: Point) {
        guard popover == nil else {
            return
        }
        window.setFrameTopLeftPoint(NSPoint(x: position.x, y: mainScreenTop - position.y))
    }

    /// Shows the window and makes it the key window; a status item's, in its popover, under the icon.
    func show() {
        if let popover {
            showPopover(popover)
            return
        }
        isShown = true
        window.makeKeyAndOrderFront(nil)
    }

    /// Shows the popover under the status item's icon, activates the application, so that the page receives the
    /// keyboard, and reports the focus of the popover's window.
    private func showPopover(_ popover: NSPopover) {
        guard let button = owner?.statusItem?.native?.button else {
            return
        }
        isShown = true
        if !popover.isShown {
            // The user has just clicked the status item, which doesn't activate the application.
            NSApp.requestActivation(overOtherApplications: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            button.highlight(true)
            if let popoverWindow = contentView.window {
                observeFocus(of: popoverWindow)
            }
        }
        contentView.window?.makeKey()
    }

    /// Reports the focus of the popover's window to the owner, until the popover closes.
    private func observeFocus(of popoverWindow: NSWindow) {
        removePopoverFocusObservers()
        let center = NotificationCenter.default
        popoverFocusObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: popoverWindow, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.owner?.didGainFocus()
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

    /// Stops reporting the focus of the popover's window.
    private func removePopoverFocusObservers() {
        for observer in popoverFocusObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        popoverFocusObservers = []
    }

    /// Shows the window, even if it's minimised, makes it the key window, and activates the application, if the system
    /// allows it.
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

    /// Hides the window without closing it.
    func hide() {
        isShown = false
        if let popover {
            // The delegate hears of it, as when the popover closes itself.
            popover.performClose(nil)
            return
        }
        window.orderOut(nil)
    }

    /// Minimises the window into the Dock, if it can be minimised. A status item's window can't.
    func minimize() {
        guard popover == nil, window.styleMask.contains(.miniaturizable), !window.isMiniaturized else {
            return
        }
        window.miniaturize(nil)
    }

    /// Zooms the window to fill its screen, as far as its largest size allows, bringing it back from the Dock first if
    /// it's minimised, unless the user can't resize it. A window that already counts as maximised stays as it is.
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

    /// Brings the window back from the Dock as it was, or takes it out of full screen, or zooms a maximised window back
    /// to its earlier frame.
    func restore() {
        guard popover == nil else {
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        else if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        else if isMaximized, window.isZoomed {
            window.zoom(nil)
        }
    }

    /// Makes the application's icon in the Dock bounce, once or until the application is activated, replacing the
    /// window's last request. AppKit does nothing while the application is active.
    func requestAttention(_ request: AttentionRequest) {
        cancelAttentionRequest()
        attentionRequest = NSApp.requestUserAttention(request == .critical ? .criticalRequest : .informationalRequest)
    }

    /// Ends the window's last request for the user's attention, if AppKit hasn't ended it.
    func cancelAttentionRequest() {
        if let attentionRequest {
            NSApp.cancelUserAttentionRequest(attentionRequest)
            self.attentionRequest = nil
        }
    }

    /// Destroys the native objects, after taking the overlays away, so that the application's views are left without a
    /// superview. The window cannot be used afterwards.
    func tearDown() {
        isShown = false
        cancelAttentionRequest()
        shaper?.tearDown()
        removeOverlays { _ in true }
        webView.tearDown()
        // Tracking areas don't hold their owner.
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
            // Without a delegate, the window no longer counts; another may become the main one afterwards.
            Desktop.shared.platform.showMenuBar(of: NSApp.mainWindow)
        }
        menuBar = nil
    }

    // MARK: Overlays

    /// Shows `view` above the page and the overlays added before it, or moves it to the top if it's one of them.
    func addOverlay(_ view: NSView) {
        pageContainer.addSubview(view)
    }

    /// Removes the overlays for which `shouldBeRemoved` returns `true`, asked from the bottom up. The webview is never
    /// asked.
    func removeOverlays(where shouldBeRemoved: (NSView) -> Bool) {
        for view in pageContainer.overlays where shouldBeRemoved(view) {
            view.removeFromSuperview()
        }
    }

    // MARK: Shape

    /// Asks the owner for its shape at the current size, and cuts the window to it.
    ///
    /// In full screen, the window is a rectangle, and the owner isn't asked. A window with a frame, or a status item's,
    /// has no shaper: its shape is asked for only when it's attached and when it's invalidated, and one other than a
    /// rectangle is a programming error, reported once.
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

    // MARK: Page

    /// Loads a page in the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Sets the opacity with which the webview is drawn, from 0 to 1.
    func setWebViewOpacity(_ opacity: Double) {
        webView.webView.alphaValue = CGFloat(opacity)
    }

    /// Measures the size of the content area that fits the page, as a best effort, within the screen and
    /// `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let available = window.contentRect(forFrameRect: screen).size
        var maximum = Size(width: available.width, height: available.height)
        if let largest {
            maximum.width = min(maximum.width, largest.width)
            maximum.height = min(maximum.height, largest.height)
        }
        webView.measurePage(minimum: minimum, maximum: maximum, completion: completion)
    }

    // MARK: Drag regions

    /// The page pressed one of its drag regions: one click moves the window, and two do what double-clicking a title
    /// bar does. Only a real click in this window counts, so a script can't move the window on its own.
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

    /// Zooms or minimises the window, or does nothing, as the user chose in the system's settings for double-clicking a
    /// title bar.
    private func doubleClickTitleBar() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize":
            if window.styleMask.contains(.miniaturizable) {
                window.miniaturize(nil)
            }
        case "None":
            break
        default:
            if window.styleMask.contains(.resizable) {
                window.zoom(nil)
            }
        }
    }

    // MARK: Mouse

    /// The mouse entered the content area, which counts only over the window's shape, if it has one.
    @objc(mouseEntered:)
    func mouseEntered(with event: NSEvent) {
        updateMouse(isInside: isOverShape(event))
    }

    /// The mouse moved in the content area. If the window appeared under the mouse, AppKit doesn't report that it
    /// entered. Over a part that the window's shape leaves out, the mouse counts as outside.
    @objc(mouseMoved:)
    func mouseMoved(with event: NSEvent) {
        updateMouse(isInside: isOverShape(event))
    }

    /// Whether the mouse event of the content view's tracking area happened over the window's shape: anywhere in the
    /// content area, if it has none.
    private func isOverShape(_ event: NSEvent) -> Bool {
        guard let shaper, shaper.isShaped else {
            return true
        }
        return shaper.covers(windowLocation: event.locationInWindow)
    }

    /// The mouse left the content area.
    @objc(mouseExited:)
    func mouseExited(with event: NSEvent) {
        updateMouse(isInside: false)
    }

    /// Calls `mouseDidEnter()` or `mouseDidLeave()` if it changed whether the mouse is in the content area.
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

    /// Whether the window counts as maximised: full screen, or more than 90% of its screen's available area.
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

    /// Calls `didMaximize()` or `didRestore()` if the maximised state changed.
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
    /// Notes that the popover closed, whether the user clicked elsewhere or the window was hidden, and tells the status
    /// item, which no longer highlights its icon.
    func popoverDidClose(_ notification: Notification) {
        isShown = false
        removePopoverFocusObservers()
        owner?.statusItem?.native?.windowDidClose()
    }
}

// MARK: - NSWindowDelegate

extension NativeWindow: NSWindowDelegate {
    /// Asks the window asynchronously, and closes it later if it agrees.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        owner?.requestClose()
        return false
    }

    /// Cuts the window to its shape at its new size, reports size changes, and the maximised state once the resize has
    /// ended.
    func windowDidResize(_ notification: Notification) {
        if shaper != nil {
            updateShape()
        }
        let size = contentSize
        if size != reportedSize {
            reportedSize = size
            owner?.didResize(to: size)
        }
        if !window.inLiveResize {
            updateMaximized()
        }
    }

    /// Updates the maximised state when the user stops resizing.
    func windowDidEndLiveResize(_ notification: Notification) {
        updateMaximized()
    }

    /// Reports position changes.
    func windowDidMove(_ notification: Notification) {
        let position = position
        if position != reportedPosition {
            reportedPosition = position
            owner?.didMove(to: position)
        }
    }

    /// Updates the maximised state, which depends on the screen.
    func windowDidChangeScreen(_ notification: Notification) {
        updateMaximized()
    }

    /// Makes the window a rectangle before it goes into full screen.
    func windowWillEnterFullScreen(_ notification: Notification) {
        isEnteringFullScreen = true
        if shaper != nil {
            updateShape()
        }
    }

    /// Gives the window its shape back when it couldn't go into full screen.
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isEnteringFullScreen = false
        if shaper != nil {
            updateShape()
        }
    }

    /// Updates the maximised state: full screen counts as maximised.
    func windowDidEnterFullScreen(_ notification: Notification) {
        isEnteringFullScreen = false
        if shaper != nil {
            updateShape()
        }
        updateMaximized()
    }

    /// Gives the window its shape back, and updates the maximised state, after leaving full screen.
    func windowDidExitFullScreen(_ notification: Notification) {
        if shaper != nil {
            updateShape()
        }
        updateMaximized()
    }

    /// Reports that the window was minimised.
    func windowDidMiniaturize(_ notification: Notification) {
        displayState = .minimized
        owner?.displayStateDidChange(to: .minimized)
    }

    /// Reports that the window is back, maximised or restored.
    func windowDidDeminiaturize(_ notification: Notification) {
        displayState = isMaximized ? .maximized : .normal
        owner?.displayStateDidChange(to: displayState)
    }

    /// Reports that the mouse left a window that can no longer be seen: AppKit may not report it.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if !window.occlusionState.contains(.visible) {
            updateMouse(isInside: false)
        }
    }

    /// Shows the window's menu bar, or the application's if it has none.
    func windowDidBecomeMain(_ notification: Notification) {
        Desktop.shared.platform.showMenuBar(of: window)
    }

    /// Shows the application's menu bar, until another window becomes the main one.
    func windowDidResignMain(_ notification: Notification) {
        Desktop.shared.platform.showMenuBar(of: nil)
    }

    /// Reports that the window gained keyboard focus.
    func windowDidBecomeKey(_ notification: Notification) {
        owner?.didGainFocus()
    }

    /// Reports that the window lost keyboard focus.
    func windowDidResignKey(_ notification: Notification) {
        owner?.didLoseFocus()
    }
}
