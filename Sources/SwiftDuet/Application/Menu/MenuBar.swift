// MARK: - MenuBar

/// The menus of a window, or of the application: the titles along the top, each of which opens a ``Menu``.
///
/// A window gives its menu bar by overriding ``Window/menuBar``, and the application by its delegate's
/// ``DesktopDelegate/menuBar``. Both are read again when ``Window/updateMenuBar()`` or ``Desktop/updateMenuBar()``
/// is called, so the menus follow the state:
///
/// ```swift
/// @Exposed final class EditorWindow: Window {
///     @Tell var document = Document()
///
///     override var menuBar: MenuBar? {
///         MenuBar {
///             Menu.application
///             Menu("&File") {
///                 MenuItem("&Save", shortcut: "s") { self.save() }
///                     .enabled(document.isModified)
///                 MenuItem.close
///             }
///             Menu.edit
///             Menu.window
///         }
///     }
///
///     @Invocable func type(_ text: String) {
///         document.insert(text)
///         updateMenuBar()
///     }
/// }
/// ```
///
/// macOS has a single menu bar, at the top of the screen. It's the menu bar of the main window, if that window has one,
/// and otherwise the application's. Windows has a menu bar in each window. A window shows its own; the application's is
/// shown by the first window attached when no other was, unless that window has its own. A window without a frame
/// doesn't show its menu bar, but its shortcuts work.
///
/// Write what differs between platforms with `#if`, inside the builder:
///
/// ```swift
/// Menu("&File") {
///     MenuItem("&Open…", shortcut: "o") { self.open() }
///     #if os(Windows)
///     MenuItem.separator
///     MenuItem.quit
///     #endif
/// }
/// ```
public struct MenuBar: Sendable {
    /// The menus, in order.
    public var menus: [Menu]

    /// Creates a menu bar from an array of menus.
    ///
    /// - Parameter menus: The menus, in order.
    public init(_ menus: [Menu]) {
        self.menus = menus
    }

    /// Creates a menu bar whose menus are written in a closure.
    ///
    /// - Parameter menus: The menus, in order.
    public init(@MenuBarBuilder _ menus: () -> [Menu]) {
        self.menus = menus()
    }

    /// The standard menu bar: the application menu, File with Close, Edit and Window.
    ///
    /// On macOS, it's the application's menu bar when its delegate gives none of its own. The application menu and the
    /// Window menu are only macOS's, so on Windows it has File and Edit. Its titles are those of
    /// ``Desktop/standardTexts``.
    @MainActor
    public static var standard: MenuBar {
        MenuBar {
            Menu.application
            Menu(StandardTexts.inUse.fileMenu) {
                MenuItem.close
            }
            Menu.edit
            Menu.window
        }
    }
}

// MARK: - MenuBarBuilder

/// Builds the menus of a ``MenuBar`` from a closure, with `if`, `for` and `#if`.
@resultBuilder
public enum MenuBarBuilder {
    /// Takes a menu.
    public static func buildExpression(_ menu: Menu) -> [Menu] {
        [menu]
    }

    /// Takes several menus.
    public static func buildExpression(_ menus: [Menu]) -> [Menu] {
        menus
    }

    /// Joins the menus of the statements, in order.
    public static func buildBlock(_ parts: [Menu]...) -> [Menu] {
        parts.flatMap(\.self)
    }

    /// Takes the menus of an `if` without an `else`, if any.
    public static func buildOptional(_ menus: [Menu]?) -> [Menu] {
        menus ?? []
    }

    /// Takes the menus of the first branch of an `if` or a `switch`.
    public static func buildEither(first menus: [Menu]) -> [Menu] {
        menus
    }

    /// Takes the menus of the second branch of an `if` or a `switch`.
    public static func buildEither(second menus: [Menu]) -> [Menu] {
        menus
    }

    /// Joins the menus of each pass of a `for` loop.
    public static func buildArray(_ parts: [[Menu]]) -> [Menu] {
        parts.flatMap(\.self)
    }

    /// Takes the menus of an `if #available`.
    public static func buildLimitedAvailability(_ menus: [Menu]) -> [Menu] {
        menus
    }
}
