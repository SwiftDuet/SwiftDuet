// MARK: - MenuItem

/// An item inside a ``Menu``: a custom action, standard system command, submenu, or separator.
///
/// Custom items specify a title, an optional shortcut, and a synchronous `@MainActor` action closure (launch a `Task`
/// inside for asynchronous work; strong `self` captures are released when the menu bar is replaced or the window
/// closes):
///
/// ```swift
/// MenuItem("&Save", shortcut: "s") { self.save() }
///     .enabled(document.isModified)
/// ```
///
/// Standard items (such as ``quit``, ``copy``, or ``close``) adopt OS-appropriate actions, shortcuts, and titles from
/// ``Desktop/standardTexts``; unsupported items on a platform (such as ``hide`` on Windows) are omitted automatically.
/// Chain modifiers to override titles or shortcuts per item.
///
/// Prefixing a letter with `&` marks its Alt-key mnemonic on Windows and Linux (`&&` produces a literal `&`; macOS
/// strips the first `&`).
public struct MenuItem: Sendable {
    /// Backing item kind.
    enum Content: Sendable {
        /// Custom application action.
        case action(@MainActor () -> Void)
        /// System-standard command.
        case standard(StandardMenuItem)
        /// Nested submenu.
        case submenu(Menu)
        /// Horizontal divider line.
        case separator
    }

    /// Displayed label (`&` marks keyboard mnemonics on Windows/Linux).
    ///
    /// For submenus, initialised from the submenu's title.
    public var title: String

    /// Keyboard shortcut triggering this item, or `nil` if none.
    public var shortcut: KeyboardShortcut?

    /// Whether the user can select this item (defaults to `true`).
    ///
    /// On macOS, standard editing items auto-disable when no responder handles them (such as ``copy`` with no active
    /// selection). Items inside a disabled menu are also disabled.
    public var isEnabled = true

    /// Whether the item displays a checkmark (defaults to `false`).
    public var isChecked = false

    /// Backing item kind.
    let content: Content

    /// Child menu opened by this item, or `nil` if not a submenu.
    public var submenu: Menu? {
        switch content {
        case let .submenu(menu):
            menu
        default:
            nil
        }
    }

    /// Whether this entry is a visual separator.
    public var isSeparator: Bool {
        switch content {
        case .separator:
            true
        default:
            false
        }
    }

    /// Creates a custom action menu item.
    ///
    /// ```swift
    /// MenuItem("&Open…", shortcut: "o") { self.open() }
    /// ```
    ///
    /// - Parameters:
    ///   - title: Label (`&` marks mnemonics).
    ///   - shortcut: Optional keyboard shortcut.
    ///   - action: Synchronous `@MainActor` closure invoked when selected.
    public init(_ title: String, shortcut: KeyboardShortcut? = nil, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.shortcut = shortcut
        content = .action(action)
    }

    /// Creates an item that opens a submenu (``Menu`` expressions inside ``MenuBuilder`` wrap themselves
    /// automatically).
    ///
    /// - Parameter submenu: Submenu whose title is used as the item's label.
    public init(submenu: Menu) {
        title = submenu.title
        isEnabled = submenu.isEnabled
        content = .submenu(submenu)
    }

    /// Creates a standard menu item using its localised title from ``Desktop/standardTexts`` and platform shortcut.
    @MainActor
    init(standard: StandardMenuItem) {
        title = StandardTexts.inUse.title(of: standard)
        shortcut = standard.platformShortcut
        content = .standard(standard)
    }

    /// Creates a separator entry.
    private init() {
        title = ""
        content = .separator
    }

    // MARK: Standard items

    /// Visual divider between menu item groups (leading, trailing, and consecutive separators are stripped
    /// automatically).
    public static var separator: MenuItem {
        .init()
    }

    /// About item (macOS only): opens the standard panel using app metadata from `Info.plist`.
    @MainActor public static var about: MenuItem {
        .init(standard: .about)
    }

    /// Creates a custom Settings/Preferences menu item with its platform title (``StandardTexts/settings``) and
    /// shortcut (`⌘,` on macOS, `Ctrl+,` on Windows/Linux).
    ///
    /// Place inside ``Menu/application(_:)`` on macOS, and inside another menu such as Edit on Windows and Linux (since
    /// the application menu is macOS-only):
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
    /// Supports modifiers such as ``title(_:)`` and ``shortcut(_:)`` just like other items.
    ///
    /// - Parameter action: Synchronous closure invoked when selected (typically opening your settings window).
    /// - Returns: Configured Settings menu item.
    @MainActor
    public static func settings(action: @escaping @MainActor () -> Void) -> MenuItem {
        .init(StandardTexts.inUse.settings, shortcut: platformSettingsShortcut, action: action)
    }

    /// Services submenu (macOS only).
    @MainActor public static var services: MenuItem {
        .init(standard: .services)
    }

    /// Hide item (macOS only, `⌘H`).
    @MainActor public static var hide: MenuItem {
        .init(standard: .hide)
    }

    /// Hide Others item (macOS only, `⌥⌘H`).
    @MainActor public static var hideOthers: MenuItem {
        .init(standard: .hideOthers)
    }

    /// Show All item (macOS only).
    @MainActor public static var showAll: MenuItem {
        .init(standard: .showAll)
    }

    /// Quit/Exit item requesting termination via ``Desktop/terminate()`` (`⌘Q` on macOS, `Ctrl+Q` on Linux, and
    /// shortcutless Exit in the File menu on Windows where `Alt+F4` closes windows).
    @MainActor public static var quit: MenuItem {
        .init(standard: .quit)
    }

    /// Undo item (`⌘Z` / `Ctrl+Z`) acting on page text.
    @MainActor public static var undo: MenuItem {
        .init(standard: .undo)
    }

    /// Redo item (`⇧⌘Z` on macOS / `Ctrl+Y` on Windows / `Ctrl+Shift+Z` on Linux) acting on page text.
    @MainActor public static var redo: MenuItem {
        .init(standard: .redo)
    }

    /// Cut item (`⌘X` / `Ctrl+X`).
    @MainActor public static var cut: MenuItem {
        .init(standard: .cut)
    }

    /// Copy item (`⌘C` / `Ctrl+C`).
    @MainActor public static var copy: MenuItem {
        .init(standard: .copy)
    }

    /// Paste item (`⌘V` / `Ctrl+V`).
    @MainActor public static var paste: MenuItem {
        .init(standard: .paste)
    }

    /// Delete item (`Delete` on Windows/Linux).
    @MainActor public static var delete: MenuItem {
        .init(standard: .delete)
    }

    /// Select All item (`⌘A` / `Ctrl+A`).
    @MainActor public static var selectAll: MenuItem {
        .init(standard: .selectAll)
    }

    /// Close item (`⌘W` / `Ctrl+W`) requesting window close on the key/focused window (or host window on Windows).
    @MainActor public static var close: MenuItem {
        .init(standard: .close)
    }

    /// Minimize item (macOS only, `⌘M`).
    @MainActor public static var minimize: MenuItem {
        .init(standard: .minimize)
    }

    /// Zoom item (macOS only).
    @MainActor public static var zoom: MenuItem {
        .init(standard: .zoom)
    }

    /// Enter/Exit Full Screen item (macOS only, `⌃⌘F`).
    @MainActor public static var toggleFullScreen: MenuItem {
        .init(standard: .toggleFullScreen)
    }

    /// Bring All to Front item (macOS only).
    @MainActor public static var bringAllToFront: MenuItem {
        .init(standard: .bringAllToFront)
    }

    // MARK: Modifiers

    /// Returns a copy with `title` (helpful for overriding a standard item title; use ``Desktop/standardTexts`` for
    /// app-wide localisation).
    ///
    /// ```swift
    /// MenuItem.close.title("Close &Album")
    /// ```
    ///
    /// - Parameter title: Label (`&` marks mnemonics).
    /// - Returns: Updated item copy.
    public func title(_ title: String) -> MenuItem {
        var item = self
        item.title = title
        return item
    }

    /// Returns a copy with `shortcut` (or `nil` to clear the shortcut).
    ///
    /// - Parameter shortcut: Keyboard shortcut, or `nil` for none.
    /// - Returns: Updated item copy.
    public func shortcut(_ shortcut: KeyboardShortcut?) -> MenuItem {
        var item = self
        item.shortcut = shortcut
        return item
    }

    /// Returns a copy whose enabled state matches `isEnabled`.
    ///
    /// ```swift
    /// MenuItem("&Undo", shortcut: "z") { self.undo() }
    ///     .enabled(history.canUndo)
    /// ```
    ///
    /// - Parameter isEnabled: Whether users can select this item.
    /// - Returns: Updated item copy.
    public func enabled(_ isEnabled: Bool) -> MenuItem {
        var item = self
        item.isEnabled = isEnabled
        return item
    }

    /// Returns a copy with its checked state set to `isChecked`.
    ///
    /// ```swift
    /// for tool in Tool.allCases {
    ///     MenuItem(tool.title) { self.select(tool) }
    ///         .checked(tool == selectedTool)
    /// }
    /// ```
    ///
    /// - Parameter isChecked: Whether the item displays a checkmark.
    /// - Returns: Updated item copy.
    public func checked(_ isChecked: Bool) -> MenuItem {
        var item = self
        item.isChecked = isChecked
        return item
    }
}

// MARK: - StandardMenuItem

/// Built-in system menu command identifier resolved per platform for availability, titles, and shortcuts.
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

    /// Whether this command operates on web page text/focus (allowing the page to handle its shortcut first).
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
