import Foundation
import WindowsLayerBindings

// MARK: - NativeWindow

/// The Win32 window of an attached ``Window``, which shows its ``WebView2``.
///
/// It turns the window's events, which arrive a moment after they happen, into the owner's, and passes page operations
/// to the webview.
///
/// A ``StatusItem``'s window is shown without a frame beside the item's icon instead, as the notification area's own
/// windows are: above the other windows, without a button in the taskbar, and hidden when it loses the focus. Its
/// title, its position and the settings of its configuration, other than its webview's, are ignored.
@MainActor
final class NativeWindow {
    /// The window this native window belongs to.
    private weak var owner: Window?
    /// Win32's window.
    let window: Win32Window
    /// The webview that shows the page.
    let webView: WebView2
    /// Whether the window was shown and not hidden since.
    private(set) var isShown = false
    /// The window's own menu bar, or `nil` if it has none.
    private var ownMenuBar: ResolvedMenuBar?
    /// The menu bar that the window shows: its own, the application's, or none.
    private var shownMenuBar: ResolvedMenuBar?
    /// The menus last given to the layer's window, so that a menu bar that didn't change isn't made again.
    private var shownMenus: [Win32Window.MenuItem] = []
    /// Whether the window can be closed, without which Close is disabled.
    private let canClose: Bool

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
        ownMenuBar = menuBar
        canClose = configuration.win32.isCloseEnabled
        if configuration.win32.isOwnedByActiveWindow, configuration.win32.owner != nil {
            programmingError(
                "\(type(of: owner)) has both an owner and isOwnedByActiveWindow in its configuration's win32 settings; "
                    + "it keeps the owner"
            )
        }
        var options = owner.statusItem == nil ? Self.options(of: configuration.win32) : Self.statusItemWindowOptions
        options.title = owner.title
        options.contentSize = CGSize(size)
        do {
            window = try Win32Window(options) { [weak owner] event in
                Self.pass(event, to: owner)
            }
        }
        catch {
            preconditionFailure("SwiftDuet: could not create a window: \(error)")
        }
        webView = WebView2(
            owner: owner,
            window: window,
            drawsBackground: configuration.win32.webViewDrawsBackground
        )
        if owner.statusItem == nil {
            // Before the window is placed, because the menu bar makes its frame taller.
            Desktop.shared.platform.windowWillAttach(owner)
            showMenuBar()
            setPosition(place(self))
        }
        window.startReporting()
        webView.openExternally = { url in
            SystemShell.open(url)
        }
    }

    /// What a window with `settings` is like.
    private static func options(of settings: Win32WindowConfiguration) -> Win32Window.Options {
        var options = Win32Window.Options()
        options.minimumContentSize = settings.minimumClientSize.map { CGSize($0) }
        options.maximumContentSize = settings.maximumClientSize.map { CGSize($0) }
        options.owner = settings.owner?.native?.window
        options.followsActiveWindow = settings.isOwnedByActiveWindow && settings.owner == nil
        options.hasFrame = settings.style.contains(.caption)
        options.canResize = settings.style.contains(.thickFrame)
        options.canMinimize = settings.style.contains(.minimizeBox)
        options.canMaximize = settings.style.contains(.maximizeBox)
        options.canClose = settings.isCloseEnabled
        options.isToolWindow = settings.extendedStyle.contains(.toolWindow)
        options.isTopmost = settings.extendedStyle.contains(.topmost)
        options.isOpaque = settings.isOpaque
        options.iconPath = settings.icon?.windowsPath
        options.iconPNG = settings.pngIcon
        return options
    }

    /// What a status item's window is like: without a frame or a button in the taskbar, above the other windows, as the
    /// windows that the notification area's icons show.
    private static var statusItemWindowOptions: Win32Window.Options {
        var options = Win32Window.Options()
        options.hasFrame = false
        options.canResize = false
        options.canMinimize = false
        options.canMaximize = false
        options.isToolWindow = true
        options.isTopmost = true
        return options
    }

    /// Passes an event to the window it belongs to.
    private static func pass(_ event: Win32Window.Event, to owner: Window?) {
        switch event {
        case .closeRequested: owner?.requestClose()
        case let .resized(size): owner?.didResize(to: Size(size))
        case let .moved(position): owner?.didMove(to: Point(position))
        case .minimized: owner?.didMinimize()
        case .maximized: owner?.didMaximize()
        case .restored: owner?.didRestore()
        case .focused: owner?.didGainFocus()
        case .unfocused:
            owner?.native?.hideFromStatusItem()
            owner?.didLoseFocus()
        case .mouseEntered: owner?.mouseDidEnter()
        case .mouseLeft: owner?.mouseDidLeave()
        case let .menuItemChosen(id): owner?.native?.menuItemChosen(id)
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
        let menus = bar?.menus.map { Win32Window.MenuItem($0, canClose: canClose) } ?? []
        guard menus != shownMenus else {
            return
        }
        shownMenus = menus
        window.setMenuBar(menus)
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
        Size(window.geometry.contentSize)
    }

    /// The top-left corner of the frame, measured from the top-left corner of the main screen.
    var position: Point {
        frame.origin
    }

    /// The window's frame, including its title bar, measured from the top-left corner of the main screen. The frame of
    /// a minimised window is the one it goes back to.
    var frame: Rect {
        Rect(window.geometry.frame)
    }

    /// The visible area of the window's screen, without the taskbar, measured from the top-left corner of the main
    /// screen.
    var screenArea: Rect {
        Rect(window.geometry.screenArea)
    }

    /// Sets the title bar's text.
    func setTitle(_ title: String) {
        window.setTitle(title)
    }

    /// Resizes the window's content area, keeping its top-left corner in place.
    func setContentSize(_ size: Size) {
        window.setContentSize(CGSize(size))
    }

    /// Moves the window's top-left corner, including its frame, to `position`.
    func setPosition(_ position: Point) {
        window.setPosition(CGPoint(x: position.x, y: position.y))
    }

    /// Shows the window and makes it the active one; a status item's, beside the item's icon, in front of the others.
    func show() {
        isShown = true
        if let statusItem = owner?.statusItem {
            showBeside(statusItem)
            return
        }
        window.show()
    }

    /// Shows the window, even if it's minimised, makes it the active one, and brings the application to the front, if
    /// the system allows it.
    func activate() {
        isShown = true
        if let statusItem = owner?.statusItem {
            showBeside(statusItem)
            return
        }
        window.activate()
    }

    /// Shows a status item's window beside the item's icon, and activates it, so that the page receives the keyboard
    /// and a click elsewhere hides it. The click on the icon lets the application come to the front.
    private func showBeside(_ statusItem: StatusItem) {
        statusItem.native?.place(window)
        window.activate()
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
        window.hide()
    }

    /// Flashes the window's button in the taskbar, or its owner's, and for a critical request its title bar too,
    /// replacing the window's last request. Nothing happens while the window is the active one.
    func requestAttention(_ request: AttentionRequest) {
        window.requestAttention(request == .critical ? .critical : .informational)
    }

    /// Ends the window's request for the user's attention, if it has one.
    func cancelAttentionRequest() {
        window.cancelAttentionRequest()
    }

    /// Destroys the native objects. The window cannot be used afterwards.
    func tearDown() {
        isShown = false
        webView.tearDown()
        window.close()
    }

    // MARK: Page

    /// Loads a page in the webview.
    func load(_ page: any Page) {
        webView.load(page)
    }

    /// Measures the size of the content area that fits the page, as a best effort, within the screen and
    /// `largest`.
    func measurePage(minimum: Size, maximum largest: Size?, completion: @escaping @MainActor (Size?) -> Void) {
        var maximum = Size(window.geometry.largestContentSize)
        if let largest {
            maximum.width = min(maximum.width, largest.width)
            maximum.height = min(maximum.height, largest.height)
        }
        webView.measurePage(minimum: minimum, maximum: maximum, completion: completion)
    }

    /// The page pressed one of its drag regions: one click moves the window, and two do what double-clicking a title
    /// bar does. Only a real press in this window counts, so a script can't move the window on its own.
    func dragRegionPressed(clicks: Int) {
        window.pressTitleBar(clicks: clicks)
    }
}

// MARK: - Conversions

extension CGSize {
    /// Creates Foundation's form of a size.
    init(_ size: Size) {
        self.init(width: size.width, height: size.height)
    }
}

extension Size {
    /// Creates a size from Foundation's form.
    init(_ size: CGSize) {
        self.init(width: size.width, height: size.height)
    }
}

extension Point {
    /// Creates a point from Foundation's form.
    init(_ point: CGPoint) {
        self.init(x: point.x, y: point.y)
    }
}

extension Rect {
    /// Creates a rectangle from Foundation's form.
    init(_ rectangle: CGRect) {
        self.init(origin: Point(rectangle.origin), size: Size(rectangle.size))
    }
}
