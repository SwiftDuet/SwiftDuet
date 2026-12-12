// MARK: - MenuItem

/// An entry of a ``Menu``: an item that does something when the user chooses it, a standard item, a submenu or a
/// separator.
///
/// An item of your own has a title, a shortcut if you give it one, and an action, which SwiftDuet calls on the main
/// actor when the user chooses it:
///
/// ```swift
/// MenuItem("&Save", shortcut: "s") { self.save() }
///     .enabled(document.isModified)
/// ```
///
/// The action is synchronous, like an ``Invocable(_:arguments:)`` method: to do something that takes time, start a
/// `Task`. It can capture `self` strongly, because SwiftDuet keeps it only while the window, or the application, shows
/// the menu bar.
///
/// The standard items, such as ``quit``, ``copy`` or ``close``, do what the system does, with its shortcuts and the
/// titles of ``Desktop/standardTexts``, which start as the platform's, in English, and are where an application
/// translates them. Each platform has its own items: an item that a platform doesn't have, such as ``hide`` on Windows,
/// is left out there. Modifiers change the title and the shortcut of one item.
///
/// In a title, `&` marks the letter that Windows underlines, its mnemonic, which chooses the item with Alt and that
/// letter. Write `&&` for an `&` there. macOS doesn't use mnemonics, and leaves out the first `&` of a title.
public struct MenuItem: Sendable {
    /// What the item is.
    enum Content: Sendable {
        /// An item of the application's, which runs its action.
        case action(@MainActor () -> Void)
        /// A standard item, which does what the system does.
        case standard(StandardMenuItem)
        /// A menu of its own.
        case submenu(Menu)
        /// A line between items.
        case separator
    }

    /// The text shown, in which `&` marks the mnemonic.
    ///
    /// For a submenu, it's the title the submenu was created with.
    public var title: String

    /// The key that chooses the item, or `nil` for none.
    public var shortcut: KeyboardShortcut?

    /// Whether the user can choose the item. The default is `true`.
    ///
    /// On macOS, a standard item is also disabled when nothing can do what it does, such as ``copy`` without a
    /// selection. For a submenu, it's whether the user can open it, and it starts as the submenu's own
    /// ``Menu/isEnabled``. An item in a menu that is disabled is disabled too.
    public var isEnabled = true

    /// Whether the item has a check mark beside it. The default is `false`.
    public var isChecked = false

    /// What the item is.
    let content: Content

    /// The submenu that the item opens, or `nil` if it isn't a submenu.
    public var submenu: Menu? {
        switch content {
        case let .submenu(menu):
            menu
        default:
            nil
        }
    }

    /// Whether the item is a separator.
    public var isSeparator: Bool {
        switch content {
        case .separator:
            true
        default:
            false
        }
    }

    /// Creates an item that runs an action when the user chooses it.
    ///
    /// ```swift
    /// MenuItem("&Open…", shortcut: "o") { self.open() }
    /// ```
    ///
    /// - Parameters:
    ///   - title: The text shown, in which `&` marks the mnemonic.
    ///   - shortcut: The key that chooses the item, or `nil` for none.
    ///   - action: What the item does, on the main actor.
    public init(_ title: String, shortcut: KeyboardShortcut? = nil, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.shortcut = shortcut
        content = .action(action)
    }

    /// Creates an item that opens a submenu.
    ///
    /// Inside a ``MenuBuilder``, a ``Menu`` becomes such an item by itself.
    ///
    /// - Parameter submenu: The menu that the item opens, whose title the item shows.
    public init(submenu: Menu) {
        title = submenu.title
        isEnabled = submenu.isEnabled
        content = .submenu(submenu)
    }

    /// Creates a standard item, with its title in ``Desktop/standardTexts`` and the platform's shortcut.
    @MainActor
    init(standard: StandardMenuItem) {
        title = StandardTexts.inUse.title(of: standard)
        shortcut = standard.platformShortcut
        content = .standard(standard)
    }

    /// Creates a separator.
    private init() {
        title = ""
        content = .separator
    }

    // MARK: Standard items

    /// A line between groups of items.
    ///
    /// Separators at the start or the end of a menu, or next to another, are left out.
    public static var separator: MenuItem {
        .init()
    }

    /// About, on macOS: shows the application's name, version and copyright, from its `Info.plist`.
    @MainActor public static var about: MenuItem {
        .init(standard: .about)
    }

    /// Creates the item that opens the application's settings, with its title in ``Desktop/standardTexts`` and the
    /// platform's shortcut.
    ///
    /// The system has no settings of its own to show, so the item runs your action, as an item made with
    /// ``init(_:shortcut:action:)`` does. It takes from the platform only its shortcut, ⌘, on macOS and Ctrl+, on
    /// Windows and Linux; its title is ``StandardTexts/settings``, which starts as the platform's: Settings… on macOS,
    /// or Preferences… on macOS 12, as the system named it then; &Settings… on Windows; and Pr&eferences on Linux, as
    /// GNOME's applications have it. Their mnemonics are free in the Edit menu.
    ///
    /// On macOS, it belongs in the application menu, after About. Other platforms leave that menu out, with its items,
    /// so give the item a place of its own there with `#if`, such as the Edit menu:
    ///
    /// ```swift
    /// MenuBar {
    ///     Menu.application {
    ///         MenuItem.about
    ///         MenuItem.separator
    ///         MenuItem.settings { self.showSettings() }
    ///         MenuItem.separator
    ///         MenuItem.services
    ///         MenuItem.separator
    ///         MenuItem.hide
    ///         MenuItem.hideOthers
    ///         MenuItem.showAll
    ///         MenuItem.separator
    ///         MenuItem.quit
    ///     }
    ///     Menu("&Edit") {
    ///         MenuItem.undo
    ///         MenuItem.redo
    ///         MenuItem.separator
    ///         MenuItem.cut
    ///         MenuItem.copy
    ///         MenuItem.paste
    ///         MenuItem.delete
    ///         MenuItem.selectAll
    ///         #if !os(macOS)
    ///         MenuItem.separator
    ///         MenuItem.settings { self.showSettings() }
    ///         #endif
    ///     }
    ///     Menu.window
    /// }
    /// ```
    ///
    /// The modifiers change its title and its shortcut, as they do those of the standard items.
    ///
    /// - Parameter action: What the item does, on the main actor, usually showing the settings window.
    /// - Returns: The Settings item.
    @MainActor
    public static func settings(action: @escaping @MainActor () -> Void) -> MenuItem {
        .init(StandardTexts.inUse.settings, shortcut: platformSettingsShortcut, action: action)
    }

    /// Services, on macOS: the system's submenu of services.
    @MainActor public static var services: MenuItem {
        .init(standard: .services)
    }

    /// Hide, on macOS: hides the application, with ⌘H.
    @MainActor public static var hide: MenuItem {
        .init(standard: .hide)
    }

    /// Hide Others, on macOS: hides the other applications, with ⌥⌘H.
    @MainActor public static var hideOthers: MenuItem {
        .init(standard: .hideOthers)
    }

    /// Show All, on macOS: shows the applications that were hidden.
    @MainActor public static var showAll: MenuItem {
        .init(standard: .showAll)
    }

    /// Quit, with ⌘Q on macOS, or Exit on Windows: asks the application to terminate, as ``Desktop/terminate()`` does.
    ///
    /// On Windows, it belongs at the end of the File menu, and has no shortcut: Alt+F4 closes a window instead.
    @MainActor public static var quit: MenuItem {
        .init(standard: .quit)
    }

    /// Undo, with ⌘Z or Ctrl+Z: undoes what the user last did in the page's text.
    @MainActor public static var undo: MenuItem {
        .init(standard: .undo)
    }

    /// Redo, with ⇧⌘Z on macOS or Ctrl+Y on Windows: does again what Undo undid in the page's text.
    @MainActor public static var redo: MenuItem {
        .init(standard: .redo)
    }

    /// Cut, with ⌘X or Ctrl+X: moves the page's selection to the clipboard.
    @MainActor public static var cut: MenuItem {
        .init(standard: .cut)
    }

    /// Copy, with ⌘C or Ctrl+C: copies the page's selection to the clipboard.
    @MainActor public static var copy: MenuItem {
        .init(standard: .copy)
    }

    /// Paste, with ⌘V or Ctrl+V: puts what the clipboard has in the page.
    @MainActor public static var paste: MenuItem {
        .init(standard: .paste)
    }

    /// Delete: deletes the page's selection. On Windows, its shortcut is Delete.
    @MainActor public static var delete: MenuItem {
        .init(standard: .delete)
    }

    /// Select All, with ⌘A or Ctrl+A: selects everything in the page, or in the field that has the keyboard.
    @MainActor public static var selectAll: MenuItem {
        .init(standard: .selectAll)
    }

    /// Close, with ⌘W or Ctrl+W: asks the window to close, as its close button does.
    ///
    /// On macOS, it's the key window that closes; on Windows, the window that shows the menu bar.
    @MainActor public static var close: MenuItem {
        .init(standard: .close)
    }

    /// Minimize, on macOS: minimises the key window, with ⌘M.
    @MainActor public static var minimize: MenuItem {
        .init(standard: .minimize)
    }

    /// Zoom, on macOS: zooms the key window, as double-clicking its title bar may.
    @MainActor public static var zoom: MenuItem {
        .init(standard: .zoom)
    }

    /// Enter Full Screen, on macOS: puts the key window in full screen, or takes it out, with ⌃⌘F.
    @MainActor public static var toggleFullScreen: MenuItem {
        .init(standard: .toggleFullScreen)
    }

    /// Bring All to Front, on macOS: brings the application's windows in front of the others.
    @MainActor public static var bringAllToFront: MenuItem {
        .init(standard: .bringAllToFront)
    }

    // MARK: Modifiers

    /// Returns a copy with another title.
    ///
    /// Use it to give a standard item a title of its own; to translate them all, use ``Desktop/standardTexts``:
    ///
    /// ```swift
    /// MenuItem.close.title("Close &Album")
    /// ```
    ///
    /// - Parameter title: The text shown, in which `&` marks the mnemonic.
    /// - Returns: The changed item.
    public func title(_ title: String) -> MenuItem {
        var item = self
        item.title = title
        return item
    }

    /// Returns a copy with another shortcut.
    ///
    /// - Parameter shortcut: The key that chooses the item, or `nil` for none.
    /// - Returns: The changed item.
    public func shortcut(_ shortcut: KeyboardShortcut?) -> MenuItem {
        var item = self
        item.shortcut = shortcut
        return item
    }

    /// Returns a copy that the user can, or can't, choose.
    ///
    /// ```swift
    /// MenuItem("&Undo", shortcut: "z") { self.undo() }
    ///     .enabled(history.canUndo)
    /// ```
    ///
    /// - Parameter isEnabled: Whether the user can choose the item.
    /// - Returns: The changed item.
    public func enabled(_ isEnabled: Bool) -> MenuItem {
        var item = self
        item.isEnabled = isEnabled
        return item
    }

    /// Returns a copy with, or without, a check mark.
    ///
    /// ```swift
    /// for tool in Tool.allCases {
    ///     MenuItem(tool.title) { self.select(tool) }
    ///         .checked(tool == selectedTool)
    /// }
    /// ```
    ///
    /// - Parameter isChecked: Whether the item has a check mark.
    /// - Returns: The changed item.
    public func checked(_ isChecked: Bool) -> MenuItem {
        var item = self
        item.isChecked = isChecked
        return item
    }
}

// MARK: - StandardMenuItem

/// The items that do what the system does. Each port says which it has, with what title and shortcut.
enum StandardMenuItem: Sendable, Hashable, CaseIterable {
    case about
    case services
    case hide
    case hideOthers
    case showAll
    case quit
    case undo
    case redo
    case cut
    case copy
    case paste
    case delete
    case selectAll
    case close
    case minimize
    case zoom
    case toggleFullScreen
    case bringAllToFront

    /// Whether the item edits the page, so that its shortcut reaches the page first, and then the webview.
    var isEditing: Bool {
        switch self {
        case .undo, .redo, .cut, .copy, .paste, .delete, .selectAll: true
        default: false
        }
    }
}

// MARK: - MenuBuilder

/// Builds the items of a ``Menu`` from a closure, with `if`, `for` and `#if`.
///
/// An expression can be a ``MenuItem``, a ``Menu``, which becomes a submenu, or an array of items:
///
/// ```swift
/// Menu("&View") {
///     MenuItem("Zoom &In", shortcut: "+") { self.zoomIn() }
///     MenuItem("Zoom &Out", shortcut: "-") { self.zoomOut() }
///     MenuItem.separator
///     Menu("&Layout") {
///         for layout in Layout.allCases {
///             MenuItem(layout.title) { self.layout = layout }
///                 .checked(layout == self.layout)
///         }
///     }
///     #if os(macOS)
///     MenuItem.toggleFullScreen
///     #endif
/// }
/// ```
@resultBuilder
public enum MenuBuilder {
    /// Takes an item.
    public static func buildExpression(_ item: MenuItem) -> [MenuItem] {
        [item]
    }

    /// Takes a menu, as an item that opens it.
    public static func buildExpression(_ menu: Menu) -> [MenuItem] {
        [MenuItem(submenu: menu)]
    }

    /// Takes several items.
    public static func buildExpression(_ items: [MenuItem]) -> [MenuItem] {
        items
    }

    /// Joins the items of the statements, in order.
    public static func buildBlock(_ parts: [MenuItem]...) -> [MenuItem] {
        parts.flatMap(\.self)
    }

    /// Takes the items of an `if` without an `else`, if any.
    public static func buildOptional(_ items: [MenuItem]?) -> [MenuItem] {
        items ?? []
    }

    /// Takes the items of the first branch of an `if` or a `switch`.
    public static func buildEither(first items: [MenuItem]) -> [MenuItem] {
        items
    }

    /// Takes the items of the second branch of an `if` or a `switch`.
    public static func buildEither(second items: [MenuItem]) -> [MenuItem] {
        items
    }

    /// Joins the items of each pass of a `for` loop.
    public static func buildArray(_ parts: [[MenuItem]]) -> [MenuItem] {
        parts.flatMap(\.self)
    }

    /// Takes the items of an `if #available`.
    public static func buildLimitedAvailability(_ items: [MenuItem]) -> [MenuItem] {
        items
    }
}
