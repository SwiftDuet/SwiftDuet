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
    /// What the system knows a menu as.
    enum Role: Sendable, Hashable {
        /// An ordinary menu.
        case ordinary
        /// The application's menu, the first of the menu bar on macOS, which has its name.
        case application
        /// The menu in which macOS lists the application's windows.
        case window
        /// The menu in which macOS adds a field to search the help, and the application's commands.
        case help
    }

    /// The text shown, in which `&` marks the mnemonic.
    public var title: String

    /// The items, in order.
    public var items: [MenuItem]

    /// Whether the user can open the menu. The default is `true`.
    ///
    /// When it's `false`, the menu's items are disabled too, and their shortcuts don't work.
    public var isEnabled = true

    /// What the system knows the menu as.
    let role: Role

    /// Creates a menu from an array of items.
    ///
    /// - Parameters:
    ///   - title: The text shown, in which `&` marks the mnemonic.
    ///   - items: The items, in order. A submenu is a ``MenuItem/init(submenu:)``.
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

    /// Returns a copy that the user can, or can't, open.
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
    /// - Parameter isEnabled: Whether the user can open the menu. When it's `false`, its items are disabled too, and
    /// their shortcuts don't work.
    /// - Returns: The changed menu.
    public func enabled(_ isEnabled: Bool) -> Menu {
        var menu = self
        menu.isEnabled = isEnabled
        return menu
    }

    // MARK: Presets

    /// The standard application menu, which only macOS has: About, Services, Hide, Hide Others, Show All and Quit.
    ///
    /// On macOS, the first menu of a menu bar is always the application's, and the system shows it with the
    /// application's name. Put this menu first, or one made with ``application(_:)``. Other platforms leave it out,
    /// with its items: on Windows, Exit belongs at the end of the File menu.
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

    /// Creates the application menu, which only macOS has, with other items.
    ///
    /// Use it to add other items, such as ``MenuItem/settings(action:)``:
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
    /// Other platforms leave it out, with its items.
    ///
    /// - Parameter items: The items, in order.
    /// - Returns: The application menu, titled with the application's name.
    public static func application(@MenuBuilder _ items: () -> [MenuItem]) -> Menu {
        Menu(PlatformApplication.name, items: items(), role: .application)
    }

    /// The standard Edit menu: Undo, Redo, Cut, Copy, Paste, Delete and Select All.
    ///
    /// Its items edit the page's text, as in a browser. On macOS, a menu bar without them leaves the page without the
    /// shortcuts to copy and paste. An application that undoes on its own, rather than in the page's text, writes its
    /// own Undo and Redo instead.
    ///
    /// Its title is ``StandardTexts/editMenu``, and its items' are those of ``Desktop/standardTexts``.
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

    /// The standard Window menu, which only macOS has: Minimize, Zoom and Bring All to Front, followed by the
    /// application's windows, which macOS lists by itself.
    ///
    /// Other platforms leave it out, with its items.
    @MainActor
    public static var window: Menu {
        window {
            MenuItem.minimize
            MenuItem.zoom
            MenuItem.separator
            MenuItem.bringAllToFront
        }
    }

    /// Creates the Window menu, which only macOS has, with other items.
    ///
    /// macOS lists the application's windows after the items. Other platforms leave it out, with its items.
    ///
    /// - Parameter items: The items, in order.
    /// - Returns: The Window menu, titled with ``StandardTexts/windowMenu``.
    @MainActor
    public static func window(@MenuBuilder _ items: () -> [MenuItem]) -> Menu {
        Menu(StandardTexts.inUse.windowMenu, items: items(), role: .window)
    }

    /// Creates the Help menu.
    ///
    /// On macOS, the system adds to it a field that searches the help and the application's menus.
    ///
    /// - Parameters:
    ///   - title: The text shown, in which `&` marks the mnemonic; by default, ``StandardTexts/helpMenu``.
    ///   - items: The items, in order.
    /// - Returns: The Help menu.
    @MainActor
    public static func help(_ title: String? = nil, @MenuBuilder _ items: () -> [MenuItem]) -> Menu {
        Menu(title ?? StandardTexts.inUse.helpMenu, items: items(), role: .help)
    }
}
