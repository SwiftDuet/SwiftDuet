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
            sharingProcessWith: peer?.webView
        )
        var options = isStatusItemWindow ? Self.statusItemWindowOptions : Self.options(of: settings)
        options.title = owner.title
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
            Desktop.shared.platform.windowWillAttach(owner)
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

    /// What a window with `settings` is like.
    private static func options(of settings: GTK4WindowConfiguration) -> GTKWindow.Options {
        var options = GTKWindow.Options()
        options.minimumContentSize = settings.minimumContentSize
        options.transientFor = settings.transientFor?.native?.window
        options.followsActiveWindow = settings.isTransientForActiveWindow
        options.isResizable = settings.isResizable
        options.isDeletable = settings.isDeletable
        options.isDecorated = settings.isDecorated
        options.isOpaque = settings.isOpaque
        options.pngIcon = settings.pngIcon
        return options
    }

    /// What a status item's window is like: without a frame, and of the size its window gives.
    private static var statusItemWindowOptions: GTKWindow.Options {
        var options = GTKWindow.Options()
        options.isResizable = false
        options.isDecorated = false
        return options
    }

    /// Passes an event to the window it belongs to.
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
        case .focused: owner.didGainFocus()
        case .unfocused:
            hideFromStatusItem()
            owner.didLoseFocus()
        case .mouseEntered: owner.mouseDidEnter()
        case .mouseLeft: owner.mouseDidLeave()
        case let .menuItemChosen(id): menuItemChosen(id)
        }
    }

    // MARK: Menu bar

    /// Changes the window's own menu bar, or takes it away for `nil`.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        ownMenuBar = bar
        showMenuBar()
    }

    /// Shows the window's own menu bar, or the application's if the window is the one that shows it, or none. A window
    /// without a frame has no room for it, but its shortcuts work.
    func showMenuBar() {
        let platform = Desktop.shared.platform
        let bar = ownMenuBar ?? owner.flatMap { platform.showsMenuBar(in: $0) ? platform.menuBar : nil }
        shownMenuBar = bar
        let menus = bar?.menus.map { GTKMenuItem($0, canClose: canClose) } ?? []
        guard menus != shownMenus else {
            return
        }
        shownMenus = menus
        let window = window
        let showsBar = hasFrame
        GTKThread.post {
            window.setMenuBar(menus, showsBar: showsBar)
        }
    }

    /// Does what an item of the menu bar shown does. An item that is no longer there does nothing.
    private func menuItemChosen(_ id: MenuItemID) {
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

    /// Where the window is and how large, as GTK's thread says.
    private var geometry: GTKWindow.Geometry {
        let window = window
        return GTKThread.sync {
            window.geometry
        }
    }

    /// The size of the content area.
    var contentSize: Size {
        geometry.contentSize
    }

    /// The window has no position on GTK 4, which doesn't let applications know where their windows are.
    var position: Point? {
        nil
    }

    /// The window's frame, including its title bar. GTK 4 doesn't say where it is, so its origin is the top-left corner
    /// of the screen's area.
    var frame: Rect {
        let geometry = geometry
        let content = geometry.contentSize
        let decoration = geometry.decorationSize
        return Rect(
            origin: geometry.screenArea.origin,
            size: Size(width: content.width + decoration.width, height: content.height + decoration.height)
        )
    }

    /// The area of the window's monitor. GTK 4 doesn't say which part of it panels and docks take.
    var screenArea: Rect {
        geometry.screenArea
    }

    /// Asks the window for its shape again. Windows are rectangular on this platform for now, so it does nothing.
    func updateShape() {
    }

    /// Sets the title bar's text.
    func setTitle(_ title: String) {
        let window = window
        GTKThread.post {
            window.setTitle(title)
        }
    }

    /// Resizes the window's content area.
    func setContentSize(_ size: Size) {
        let window = window
        GTKThread.post {
            window.setContentSize(size)
        }
    }

    /// Does nothing: GTK 4 doesn't let applications choose where their windows are.
    func setPosition(_ position: Point) {
    }

    /// Shows the window and makes it the active one, if the system allows it.
    func show() {
        isShown = true
        let window = window
        if owner?.statusItem != nil {
            GTKThread.post {
                window.presentForStatusItem()
            }
            return
        }
        GTKThread.post {
            window.present()
        }
    }

    /// Shows the window, even if it's minimised, and makes it the active one, if the system allows it.
    func activate() {
        isShown = true
        let window = window
        if owner?.statusItem != nil {
            GTKThread.post {
                window.presentForStatusItem()
            }
            return
        }
        GTKThread.post {
            window.activate()
        }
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
        let window = window
        GTKThread.post {
            window.hide()
        }
    }

    /// Minimises the window, as the desktop allows.
    func minimize() {
        let window = window
        GTKThread.post {
            window.minimize()
        }
    }

    /// Maximises the window, if the user can resize it, as the desktop allows.
    func maximize() {
        let window = window
        GTKThread.post {
            window.maximize()
        }
    }

    /// Brings the window back from the panel, or gives a maximised or full screen window its earlier size, as the
    /// desktop allows.
    func restore() {
        let window = window
        GTKThread.post {
            window.restore()
        }
    }

    /// Does nothing yet: GTK 4 has no request for the user's attention, and the port doesn't use the desktop's own.
    func requestAttention(_ request: AttentionRequest) {
    }

    /// Does nothing yet, as ``requestAttention(_:)``.
    func cancelAttentionRequest() {
    }

    /// Destroys the native objects, after taking the overlays away, which the application can add to another window.
    /// The window cannot be used afterwards.
    func tearDown() {
        isShown = false
        events.handle = nil
        removeOverlays { _ in true }
        webView.tearDown()
        let window = window
        GTKThread.post {
            window.destroy()
        }
    }

    // MARK: Overlays

    /// Shows `overlay` above the page and the overlays added before it, or moves it to the top if it's one of them.
    func addOverlay(_ overlay: GTKOverlay) {
        forgetOverlay(overlay)
        overlays.append(overlay)
        overlay.add(to: self)
    }

    /// Removes the overlays for which `shouldBeRemoved` returns `true`, asked from the bottom up.
    func removeOverlays(where shouldBeRemoved: (GTKOverlay) -> Bool) {
        for overlay in overlays where shouldBeRemoved(overlay) {
            forgetOverlay(overlay)
            overlay.remove()
        }
    }

    /// Takes an overlay out of ``overlays``, without changing where it's shown, because another window is about to have
    /// it.
    func forgetOverlay(_ overlay: GTKOverlay) {
        overlays.removeAll { $0 === overlay }
    }

    // MARK: Page

    /// Loads a page in the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Sets the opacity with which the webview is drawn, from 0 to 1.
    func setWebViewOpacity(_ opacity: Double) {
        let view = webView.view
        GTKThread.post {
            view.setOpacity(opacity)
        }
    }

    /// Measures the size of the content area that fits the page, as a best effort, within the screen and
    /// `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        let geometry = geometry
        let screen = geometry.screenArea.size
        let decoration = geometry.decorationSize
        var maximum = Size(width: screen.width - decoration.width, height: screen.height - decoration.height)
        if let largest {
            maximum.width = min(maximum.width, largest.width)
            maximum.height = min(maximum.height, largest.height)
        }
        webView.measurePage(minimum: minimum, maximum: maximum, completion: completion)
    }

    /// The page pressed one of its drag regions: one click moves the window, and two do what double-clicking a title
    /// bar does. Only a real press in this window counts, so a script can't move the window on its own.
    func dragRegionPressed(clicks: Int) {
        let window = window
        GTKThread.post {
            window.pressTitleBar(clicks: clicks)
        }
    }
}
