import Foundation
import WindowsLayer

// MARK: - NativeWindow

/// The layer's window of an attached ``Window``, which shows its ``WebView2``.
///
/// It turns the window's events, which arrive a moment after they happen, into the owner's, and passes page operations
/// to the webview. Sizes and positions are in points, and positions are measured from the top-left corner of the main
/// screen.
///
/// A ``StatusItem``'s window is shown without a frame beside the item's icon instead, as the notification area's own
/// windows are: above the other windows, without a button in the taskbar, and hidden when it loses the focus. Its
/// title, its position and the settings of its configuration, other than its webview's, are ignored.
@MainActor
final class NativeWindow {
    /// The window this native window belongs to.
    private weak var owner: Window?
    /// The layer's window, or `nil` once it's destroyed.
    private(set) var layerWindow: OpaquePointer?
    /// The webview that shows the page.
    let webView: WebView2
    /// Whether the window was shown and not hidden since.
    private(set) var isShown = false
    /// The window's own menu bar, or `nil` if it has none.
    private var ownMenuBar: ResolvedMenuBar?
    /// The menu bar that the window shows: its own, the application's, or none.
    private var shownMenuBar: ResolvedMenuBar?
    /// The menus last given to the layer's window, so that a menu bar that didn't change isn't made again.
    private var shownMenus: [ResolvedMenuItem] = []
    /// Whether the window can be closed, without which Close is disabled.
    private let canClose: Bool
    /// The overlays above the page, from the bottom up.
    private(set) var overlays: [Win32Overlay] = []

    /// Creates the hidden native window and webview for `owner`, with the given content size, the configuration's
    /// Windows settings and its own menu bar, and moves it where `place` says, given the new native window.
    ///
    /// WebView2 doesn't let an application choose the process of a webview, so a page never shares the process of
    /// `peer`'s; in debug builds, a warning says so.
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
            options.iconPath = memory.text(settings.icon?.windowsPath)
            if let png = settings.pngIcon {
                options.iconPNG = memory.bytes(png)
                options.iconPNGLength = png.count
            }
        }
        else {
            // As the windows that the notification area's icons show.
            options.hasFrame = false
            options.canResize = false
            options.canMinimize = false
            options.canMaximize = false
            options.isToolWindow = true
            options.isTopmost = true
        }
        let window: OpaquePointer
        do {
            // The texts and the image must live until the window is created, which the call waits for.
            defer { withExtendedLifetime(memory) {
            } }
            window = try Self.createLayerWindow(&options, context: context)
        }
        catch {
            preconditionFailure("SwiftDuet: could not create a window: \(error)")
        }
        layerWindow = window
        webView = WebView2(owner: owner, window: window, drawsBackground: settings.webViewDrawsBackground)
        context.window = self
        if owner.statusItem == nil {
            // Before the window is placed, because the menu bar makes its frame taller.
            Desktop.shared.platform.windowWillAttach(owner)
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

    // MARK: The layer's windows

    /// What an ordinary window is like, with a title and an 800 × 600 content area.
    ///
    /// - Parameter title: The title, which must live until the window is created.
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
            iconPath: nil,
            iconPNG: nil,
            iconPNGLength: 0
        )
    }

    /// Creates a hidden window of the layer's, whose events go to the native window of `context`, once it has one.
    ///
    /// - Throws: The system's error, if the window can't be created.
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

    /// Creates a hidden window of the layer's that doesn't belong to a ``Window``, whose events are ignored, such as
    /// the one in which ``PrintWebView2`` loads a document. It's destroyed with `WLWindowDestroy`.
    ///
    /// - Parameter change: Changes what the window is like: an ordinary one, without a title, by default.
    /// - Throws: The system's error, if the window can't be created.
    static func createLayerWindow(_ change: (inout WLWindowOptions) -> Void = { _ in }) throws(WindowsError)
        -> OpaquePointer {
        let memory = LayerMemory()
        var options = layerOptions(title: memory.text(""))
        change(&options)
        defer { withExtendedLifetime(memory) {
        } }
        return try createLayerWindow(&options, context: WindowContext())
    }

    /// Destroys the layer's window and its webview, if they still exist.
    private func destroyLayerWindow() {
        if let layerWindow {
            self.layerWindow = nil
            WLWindowDestroy(layerWindow)
        }
    }

    /// Where the layer's window is; all zero once it's destroyed.
    private var geometry: WLWindowGeometry {
        layerWindow.map(WLWindowGetGeometry) ?? WLWindowGeometry()
    }

    /// Handles an event of the layer's window.
    fileprivate func receive(_ event: WLWindowEvent) {
        switch event.kind {
        case .closeRequested: owner?.requestClose()
        case .resized: owner?.didResize(to: Size(event.size))
        case .moved: owner?.didMove(to: Point(event.position))
        case .minimized: owner?.displayStateDidChange(to: .minimized)
        case .maximized: owner?.displayStateDidChange(to: .maximized)
        case .restored: owner?.displayStateDidChange(to: .normal)
        case .focused: owner?.didGainFocus()
        case .unfocused:
            hideFromStatusItem()
            owner?.didLoseFocus()
        case .mouseEntered: owner?.mouseDidEnter()
        case .mouseLeft: owner?.mouseDidLeave()
        case .menuItemChosen: menuItemChosen(event.item)
        case .destroyed: break
        }
    }

    // MARK: Menu bar

    /// Changes the window's own menu bar, or takes it away for `nil`.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        ownMenuBar = bar
        showMenuBar()
    }

    /// Shows the window's own menu bar, or the application's if the window is the one that shows it, or none.
    func showMenuBar() {
        let platform = Desktop.shared.platform
        let bar = ownMenuBar ?? owner.flatMap { platform.showsMenuBar(in: $0) ? platform.menuBar : nil }
        shownMenuBar = bar
        let menus = bar?.menus ?? []
        guard menus != shownMenus, let layerWindow else {
            return
        }
        shownMenus = menus
        let memory = LayerMemory()
        let items = ResolvedMenuItem.layerItems(menus, canClose: canClose, memory: memory)
        // The layer copies the items and their texts before it returns.
        withExtendedLifetime(memory) {
            items.withUnsafeBufferPointer { WLWindowSetMenuBar(layerWindow, $0.baseAddress, $0.count) }
        }
    }

    /// Does what an item of the menu bar shown does. An item that is no longer there does nothing.
    private func menuItemChosen(_ id: UInt16) {
        guard let bar = shownMenuBar, let item = bar.item(id), item.isEnabled else {
            return
        }
        switch item.kind {
        case .action:
            bar.performAction(of: id)
        case .standard(.quit):
            Desktop.shared.terminate()
        case .standard(.close):
            if canClose {
                owner?.requestClose()
            }
        case let .standard(standard):
            if let command = standard.editCommand {
                webView.performEdit(command)
            }
        case .submenu, .separator:
            break
        }
    }

    // MARK: Window

    /// The size of the content area.
    var contentSize: Size {
        Size(geometry.contentSize)
    }

    /// The top-left corner of the frame, measured from the top-left corner of the main screen.
    var position: Point {
        frame.origin
    }

    /// The window's frame, including its title bar, measured from the top-left corner of the main screen. The frame of
    /// a minimised window is the one it goes back to.
    var frame: Rect {
        Rect(geometry.frame)
    }

    /// The visible area of the window's screen, without the taskbar, measured from the top-left corner of the main
    /// screen.
    var screenArea: Rect {
        Rect(geometry.screenArea)
    }

    /// Asks the window for its shape again. Windows are rectangular on this platform for now, so it does nothing.
    func updateShape() {
    }

    /// Sets the title bar's text.
    func setTitle(_ title: String) {
        if let layerWindow {
            title.withUTF16Text { WLWindowSetTitle(layerWindow, $0) }
        }
    }

    /// Resizes the window's content area, keeping its top-left corner in place.
    func setContentSize(_ size: Size) {
        if let layerWindow {
            WLWindowSetContentSize(layerWindow, WLSize(size))
        }
    }

    /// Moves the window's top-left corner, including its frame, to `position`.
    func setPosition(_ position: Point) {
        if let layerWindow {
            WLWindowSetPosition(layerWindow, WLPoint(position))
        }
    }

    /// Shows the window and makes it the active one; a status item's, beside the item's icon, in front of the others.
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

    /// Shows the window, even if it's minimised, makes it the active one, and brings the application to the front, if
    /// the system allows it.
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

    /// Shows a status item's window beside the item's icon, and activates it, so that the page receives the keyboard
    /// and a click elsewhere hides it. The click on the icon lets the application come to the front.
    private func showBeside(_ statusItem: StatusItem) {
        guard let layerWindow else {
            return
        }
        statusItem.native?.place(layerWindow)
        WLWindowActivate(layerWindow)
    }

    /// Hides a status item's window that lost the focus, as a click elsewhere does, and tells the item, in case the
    /// click was on its icon.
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

    /// Minimises the window, if it has a button to minimise it.
    func minimize() {
        if let layerWindow {
            WLWindowMinimize(layerWindow)
        }
    }

    /// Maximises the window, if it has a button to maximise it, which only a window that the user can resize has.
    func maximize() {
        if let layerWindow {
            WLWindowMaximize(layerWindow)
        }
    }

    /// Brings the window back from the taskbar as it was, or gives a maximised window its earlier size and place.
    func restore() {
        if let layerWindow {
            WLWindowRestore(layerWindow)
        }
    }

    /// Flashes the window's button in the taskbar, or its owner's, and for a critical request its title bar too,
    /// replacing the window's last request. Nothing happens while the window is the active one.
    ///
    /// A window that is owned has no button in the taskbar: the button of the owner at the top of its owners stands for
    /// it. The request ends when the window is activated or closed, and, for each window that flashes, when that window
    /// is activated.
    func requestAttention(_ request: AttentionRequest) {
        if let layerWindow {
            WLWindowRequestAttention(layerWindow, request == .critical ? .critical : .informational)
        }
    }

    /// Ends the window's request for the user's attention, if it has one.
    func cancelAttentionRequest() {
        if let layerWindow {
            WLWindowRequestAttention(layerWindow, .none)
        }
    }

    /// Destroys the native objects, after taking the overlays away, which the application can add to another window.
    /// The window cannot be used afterwards.
    func tearDown() {
        isShown = false
        removeOverlays { _ in true }
        webView.tearDown()
        destroyLayerWindow()
    }

    // MARK: Overlays

    /// Shows `overlay` above the page and the overlays added before it, or moves it to the top if it's one of them.
    func addOverlay(_ overlay: Win32Overlay) {
        guard let layerWindow else {
            return
        }
        forgetOverlay(overlay)
        overlays.append(overlay)
        overlay.add(to: self, layerWindow: layerWindow)
    }

    /// Removes the overlays for which `shouldBeRemoved` returns `true`, asked from the bottom up.
    func removeOverlays(where shouldBeRemoved: (Win32Overlay) -> Bool) {
        for overlay in overlays where shouldBeRemoved(overlay) {
            forgetOverlay(overlay)
            overlay.remove()
        }
    }

    /// Takes an overlay out of ``overlays``, without changing where it's shown, because another window is about to have
    /// it.
    func forgetOverlay(_ overlay: Win32Overlay) {
        overlays.removeAll { $0 === overlay }
    }

    // MARK: Page

    /// Loads a page in the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Does nothing: WebView2 shows the page in a window of its own inside the content area, which it can't draw
    /// translucent.
    func setWebViewOpacity(_ opacity: Double) {
    }

    /// Measures the size of the content area that fits the page, as a best effort, within the screen and
    /// `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        var maximum = Size(geometry.largestContentSize)
        if let largest {
            maximum.width = min(maximum.width, largest.width)
            maximum.height = min(maximum.height, largest.height)
        }
        webView.measurePage(minimum: minimum, maximum: maximum, completion: completion)
    }

    /// The page pressed one of its drag regions: one click moves the window, and two do what double-clicking a title
    /// bar does. Only a real press in this window counts, so a script can't move the window on its own.
    func dragRegionPressed(clicks: Int) {
        if let layerWindow {
            WLWindowPressTitleBar(layerWindow, Int32(clamping: clicks))
        }
    }
}

// MARK: - WindowContext

/// What the events of a layer's window pass through, which lives as long as that window.
private final class WindowContext: @unchecked Sendable {
    /// The native window the events are of, if any.
    @MainActor weak var window: NativeWindow?
}

/// Receives the events of the layer's windows, on the windows' thread, and passes them on to their native windows.
private func receiveWindowEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLWindowEvent>) {
    let event = event.pointee
    let reference = Unmanaged<WindowContext>.fromOpaque(context)
    if event.kind == .destroyed {
        reference.release()
        return
    }
    let context = reference.takeUnretainedValue()
    onMainActor {
        // It may have been destroyed meanwhile.
        if let window = context.window, window.layerWindow != nil {
            window.receive(event)
        }
    }
}
