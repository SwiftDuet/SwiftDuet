// MARK: - Menu

/// A menu: a title and the items it opens.
///
/// The menus of a ``MenuBar`` are its titles, and a menu inside another is a submenu. Write the items with a
/// ``MenuBuilder``, which takes `if`, `for` and `#if`:
///
/// ```swift
/// Menu("&File") {
///     MenuItem("&New", shortcut: "n") { self.newDocument() }
///     MenuItem("&Open…", shortcut: "o") { self.open() }
///     Menu("Open &Recent") {
///         for url in recentURLs {
///             MenuItem(url.lastPathComponent) { self.open(url) }
///         }
///     }
///     MenuItem.separator
///     MenuItem.close
/// }
/// ```
///
/// The presets are the menus that the system knows: ``application`` and ``window``, which only macOS has, ``edit`` and
/// ``help(_:_:)``. Their titles, but the application menu's, which is the application's name, and those of the
/// standard items, come from ``Desktop/standardTexts``. A menu left without items, for example because its items are
/// only for another platform, is left out.
///
/// In a title, `&` marks the mnemonic, the letter that Windows underlines, and `&&` is an `&` there. macOS leaves out
/// the first `&` of a title.
///
/// A menu that is disabled, with ``enabled(_:)``, can't be opened, and its items, with their shortcuts, are disabled
/// too.
public struct Menu: Sendable {
    /// Platform role assigned to a menu.
    enum Role: Sendable, Hashable {
        /// Standard menu.
        case ordinary
        /// Application menu (the first menu in the macOS menu bar, named after the app).
        case application
        /// Window menu where macOS lists open application windows.
        case window
        /// Help menu where macOS adds its search field alongside app commands.
        case help
    }

    /// Menu title; `&` marks the Windows mnemonic character.
    public var title: String

    /// Menu items in display order.
    public var items: [MenuItem]

    /// Whether the menu can be opened (defaults to `true`).
    ///
    /// When `false`, all contained items and their keyboard shortcuts are also disabled.
    public var isEnabled = true

    /// System role assigned to this menu.
    let role: Role

    /// Creates a menu from an array of items.
    ///
    /// - Parameters:
    ///   - title: Menu title (`&` marks the mnemonic character).
    ///   - items: Items in display order; submenus use ``MenuItem/init(submenu:)``.
    public init(_ title: String, items: [MenuItem]) {
        self.init(title, items: items, role: .ordinary)
    }

    /// Creates a menu whose items are written in a closure.
    ///
    /// - Parameters:
    ///   - title: The text shown, in which `&` marks the mnemonic.
    ///   - items: The items, in order. A ``Menu`` among them is a submenu.
    public init(_ title: String, @MenuBuilder items: () -> [MenuItem]) {
        self.init(title, items: items(), role: .ordinary)
    }

    /// Creates a menu without a title, whose items are written in a closure, for a menu shown on its own, such as a
    /// ``StatusItem``'s.
    ///
    /// ```swift
    /// override var menu: Menu? {
    ///     Menu {
    ///         MenuItem("&Pause Syncing") { self.isPaused = true }
    ///         MenuItem.separator
    ///         MenuItem.quit
    ///     }
    /// }
    /// ```
    ///
    /// - Parameter items: The items, in order. A ``Menu`` among them is a submenu.
    public init(@MenuBuilder items: () -> [MenuItem]) {
        self.init("", items: items(), role: .ordinary)
    }

    /// Creates a menu that the system knows in a given way.
    private init(_ title: String, items: [MenuItem], role: Role) {
        self.title = title
        self.items = items
        self.role = role
    }

    // MARK: Modifiers

    /// Returns a copy whose enabled state matches `isEnabled`.
    ///
    /// ```swift
    /// Menu("&Stroke") {
    ///     for width in widths {
    ///         MenuItem("\(width) px") { self.strokeWidth = width }
    ///     }
    /// }
    /// .enabled(tool.usesStroke)
    /// ```
    ///
    /// - Parameter isEnabled: Whether users can open the menu. When `false`, child items and their shortcuts are also
    /// disabled.
    /// - Returns: The updated menu.
    public func enabled(_ isEnabled: Bool) -> Menu {
        var menu = self
        menu.isEnabled = isEnabled
        return menu
    }

    // MARK: Presets

    /// Standard macOS application menu (About, Services, Hide, Hide Others, Show All, and Quit).
    ///
    /// On macOS, the first menu bar entry is always the application menu, titled automatically with the app name; place
    /// this or ``application(_:)`` first. Omitted automatically on Windows and Linux (where Exit belongs at the end of
    /// the File menu).
    @MainActor
    public static var application: Menu {
        application {
            MenuItem.about
            MenuItem.separator
            MenuItem.services
            MenuItem.separator
            MenuItem.hide
            MenuItem.hideOthers
            MenuItem.showAll
            MenuItem.separator
            MenuItem.quit
        }
    }

    /// Creates a macOS application menu with custom items (for example, adding ``MenuItem/settings(action:)``).
    ///
    /// ```swift
    /// Menu.application {
    ///     MenuItem.about
    ///     MenuItem.separator
    ///     MenuItem.settings { self.showSettings() }
    ///     MenuItem.separator
    ///     MenuItem.services
    ///     MenuItem.separator
    ///     MenuItem.hide
    ///     MenuItem.hideOthers
    ///     MenuItem.showAll
    ///     MenuItem.separator
    ///     MenuItem.quit
    /// }
    /// ```
    ///
    /// Omitted automatically on other platforms.
    ///
    /// - Parameter items: Application menu items in display order.
    /// - Returns: The application menu, titled with the application name.
    public static func application(@MenuBuilder _ items: () -> [MenuItem]) -> Menu {
        Menu(PlatformApplication.name, items: items(), role: .application)
    }

    /// Standard Edit menu (Undo, Redo, Cut, Copy, Paste, Delete, and Select All).
    ///
    /// Items act on the web page's text/selection like a browser. On macOS, omitting an Edit menu disables copy/paste
    /// shortcuts in webviews; applications implementing custom document undo/redo should build custom items instead.
    ///
    /// Titled with ``StandardTexts/editMenu`` and item labels from ``Desktop/standardTexts``.
    @MainActor
    public static var edit: Menu {
        Menu(StandardTexts.inUse.editMenu) {
            MenuItem.undo
            MenuItem.redo
            MenuItem.separator
            MenuItem.cut
            MenuItem.copy
            MenuItem.paste
            MenuItem.delete
            MenuItem.selectAll
        }
    }

    /// Standard macOS Window menu (Minimize, Zoom, and Bring All to Front), followed by system-managed open windows.
    ///
    /// Omitted automatically on other platforms.
    @MainActor
    public static var window: Menu {
        window {
            MenuItem.minimize
            MenuItem.zoom
            MenuItem.separator
            MenuItem.bringAllToFront
        }
    }

    /// Creates a macOS Window menu with custom items; open windows are appended automatically by macOS, and the menu is
    /// omitted on other platforms.
    ///
    /// - Parameter items: Window menu items in display order.
    /// - Returns: The Window menu, titled with ``StandardTexts/windowMenu``.
    @MainActor
    public static func window(@MenuBuilder _ items: () -> [MenuItem]) -> Menu {
        Menu(StandardTexts.inUse.windowMenu, items: items(), role: .window)
    }

    /// Creates a Help menu (macOS automatically adds a menu/help search field to it).
    ///
    /// - Parameters:
    ///   - title: Menu title with optional `&` mnemonic marker; defaults to ``StandardTexts/helpMenu``.
    ///   - items: Help menu items in display order.
    /// - Returns: The Help menu.
    @MainActor
    public static func help(_ title: String? = nil, @MenuBuilder _ items: () -> [MenuItem]) -> Menu {
        Menu(title ?? StandardTexts.inUse.helpMenu, items: items(), role: .help)
    }
}
