// MARK: - MenuBar

/// Top-level menu bar for a window or application, composed of ``Menu`` dropdowns.
///
/// Provide a menu bar via ``Window/menuBar`` (per window) or ``DesktopDelegate/menuBar`` (application-wide). Calling
/// ``Window/updateMenuBar()`` or ``Desktop/updateMenuBar()`` re-evaluates and updates menus dynamically:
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
/// On macOS, a single global screen menu bar displays the main window's menu bar (falling back to the application menu
/// bar). On Windows and Linux, each window displays its own menu bar (the first attached window without its own
/// displays the application menu bar instead); borderless windows hide the bar visually while preserving shortcuts.
///
/// On Windows, menus are dark when the system's theme for applications is, which takes functions that Windows doesn't
/// document. They're compiled with the `WindowsUndocumentedAPIs` package trait, which is on by default; without it,
/// menus are always light.
///
/// Use `#if` inside the builder for platform-specific items:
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
    /// Top-level menus in display order.
    public var menus: [Menu]

    /// Creates a menu bar from an array of menus.
    ///
    /// - Parameter menus: Top-level menus in display order.
    public init(_ menus: [Menu]) {
        self.menus = menus
    }

    /// Creates a menu bar using result-builder syntax.
    ///
    /// - Parameter menus: Closure producing top-level menus in display order.
    public init(@MenuBarBuilder _ menus: () -> [Menu]) {
        self.menus = menus()
    }

    /// Standard menu bar containing the Application, File (with Close), Edit, and Window menus.
    ///
    /// Used as the default macOS application menu bar when the delegate omits one. Application and Window menus are
    /// macOS-only and omitted automatically on Windows and Linux. Titles come from ``Desktop/standardTexts``.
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
