import Foundation

// MARK: - Win32WindowConfiguration

/// Window settings for Windows, named after Win32's API.
///
/// These settings mirror Win32 window styles using SwiftDuet types so a configuration compiles on every platform. They
/// default to an ordinary window. ``WindowConfiguration`` presets and modifiers update them automatically; adjust them
/// directly for Windows-specific behaviour.
public struct Win32WindowConfiguration: Sendable {
    /// Window frame elements corresponding to Win32 `WS_*` styles.
    public struct Style: OptionSet, Sendable, Hashable {
        /// Includes a minimise button, matching `WS_MINIMIZEBOX`.
        public static let minimizeBox = Style(rawValue: 1 << 0)

        /// Includes a maximise button, matching `WS_MAXIMIZEBOX`. Requires ``thickFrame`` to be effective.
        public static let maximizeBox = Style(rawValue: 1 << 1)

        /// Allows the user to resize the window, matching `WS_THICKFRAME`.
        public static let thickFrame = Style(rawValue: 1 << 2)

        /// Includes a title bar, matching `WS_CAPTION`.
        ///
        /// Without it, the window is frameless: the page fills the entire window, the user moves the window by dragging
        /// elements marked with `data-be-drag`, and if ``thickFrame`` is set, the window resizes by its edges (where
        /// the page does not receive mouse events). It can still be minimised, maximised, and closed.
        public static let caption = Style(rawValue: 1 << 3)

        /// SwiftDuet's internal bitmask value (not Win32's raw bitmask).
        public let rawValue: UInt

        /// Creates a style from its bitmask.
        ///
        /// - Parameter rawValue: The style bitmask.
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }
    }

    /// Extended window behaviours corresponding to Win32 `WS_EX_*` styles.
    public struct ExtendedStyle: OptionSet, Sendable, Hashable {
        /// Gives the window a compact tool title bar and omits it from the taskbar, matching `WS_EX_TOOLWINDOW`.
        public static let toolWindow = ExtendedStyle(rawValue: 1 << 0)

        /// Keeps the window above ordinary windows across all applications, matching `WS_EX_TOPMOST`.
        public static let topmost = ExtendedStyle(rawValue: 1 << 1)

        /// SwiftDuet's internal bitmask value (not Win32's raw bitmask).
        public let rawValue: UInt

        /// Creates a style from its bitmask.
        ///
        /// - Parameter rawValue: The style bitmask.
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }
    }

    /// A material that Windows draws behind the whole window, matching Win32's `DWM_SYSTEMBACKDROP_TYPE`.
    ///
    /// Each material follows the system's light or dark mode, and Windows draws a plain colour in its place where the
    /// user or the system turns transparency off.
    public enum SystemBackdrop: Sendable, Hashable {
        /// Mica, tinted with the user's wallpaper: the material of an application's main windows, matching
        /// `DWMSBT_MAINWINDOW`.
        case mica

        /// Mica Alt, with a stronger tint than ``mica``: the material of windows with tabs in their title bar, matching
        /// `DWMSBT_TABBEDWINDOW`.
        case micaAlt

        /// Acrylic, which blurs whatever is behind the window: the material of windows shown for a moment, matching
        /// `DWMSBT_TRANSIENTWINDOW`.
        case acrylic
    }

    /// The window frame elements. Defaults to all styles enabled.
    public var style: Style = [.caption, .minimizeBox, .maximizeBox, .thickFrame]

    /// The extended window styles. Defaults to empty.
    public var extendedStyle: ExtendedStyle = []

    /// A Boolean value indicating whether the window is opaque. Defaults to `true`.
    ///
    /// A transparent window reveals whatever is behind it wherever neither the page nor the webview paints, so
    /// ``webViewDrawsBackground`` must also be `false`. A frameless, transparent window has no system shadow or
    /// rounded corners; the page defines its shape.
    public var isOpaque = true

    /// A Boolean value indicating whether the webview draws a background behind the page, unlike WebView2 with a
    /// transparent `DefaultBackgroundColor`. Defaults to `true`.
    ///
    /// When `false`, the window background shows through wherever the page's CSS does not paint; the page's `html` and
    /// `body` elements must have transparent backgrounds.
    public var webViewDrawsBackground = true

    /// The material behind the page, or `nil` for none. Defaults to `nil`.
    ///
    /// The material shows wherever the page's CSS does not paint, so ``webViewDrawsBackground`` must also be `false`;
    /// otherwise it is a programming error. ``WindowConfiguration/systemBackdrop(_:)`` sets both:
    ///
    /// ```swift
    /// .normal.systemBackdrop(.mica)
    /// ```
    ///
    /// Requires Windows 11 version 22H2. On earlier versions, the window looks as it would without the material: if
    /// it is opaque (``isOpaque``), the webview draws its background, in ``backgroundColor`` if there is one, whatever
    /// ``webViewDrawsBackground`` says, and a warning is logged in debug builds.
    public var systemBackdrop: SystemBackdrop?

    /// A Boolean value indicating whether the user can open WebView2's developer tools, matching its settings'
    /// `AreDevToolsEnabled`. Defaults to `true` in debug builds and `false` in release builds.
    ///
    /// When `true`, the keyboard shortcuts F12 and Ctrl+Shift+I, and Inspect in the page's context menu, open the
    /// developer tools in a window of their own.
    public var webViewIsInspectable = isDebugBuild

    /// A Boolean value indicating whether files and non-file images dropped on `data-be-drop` elements reach the
    /// window. Defaults to `false`.
    ///
    /// When `true`, the page keeps its HTML5 drag events, and `be.js` posts dropped files to Swift via WebView2's
    /// `postMessageWithAdditionalObjects`. Files with a path reach ``Window/didDropFiles(_:on:)``; for a pathless file
    /// such as a browser image, Swift requests its bytes from the page and delivers images to
    /// ``Window/didDropImage(_:type:on:)``.
    public var webViewAcceptsFileDrops = false

    /// The colour shown until the page paints, instead of white, or `nil` for the system default. Defaults to `nil`.
    ///
    /// Paints the window before WebView2 is ready, and becomes WebView2's `DefaultBackgroundColor`, which also shows
    /// wherever a loaded page's CSS does not paint. The alpha channel is ignored. Has no effect on a window that isn't
    /// opaque (``isOpaque``) or shows a ``systemBackdrop``, nor on the webview when ``webViewDrawsBackground`` is
    /// `false`. Set by ``WindowConfiguration/backgroundColor(_:)``.
    public var backgroundColor: Color?

    /// A Boolean value indicating whether the user can close the window. Defaults to `true`.
    ///
    /// When `false`, both the close button and Alt+F4 are disabled. If minimise and maximise are also disabled, all
    /// title bar buttons are hidden.
    public var isCloseEnabled = true

    /// The minimum client area size the user can resize to, or `nil` for no minimum. Defaults to `nil`.
    ///
    /// Unlike Win32's `ptMinTrackSize`, this excludes the title bar and borders. Smaller ``Window/size`` values are
    /// clamped to this minimum.
    public var minimumClientSize: Size?

    /// The maximum client area size the user can resize to, or `nil` for no maximum. Defaults to `nil`.
    ///
    /// Unlike Win32's `ptMaxTrackSize`, this excludes the title bar and borders. Larger ``Window/size`` values are
    /// clamped to this maximum. If this conflicts with ``minimumClientSize``, the minimum takes precedence.
    public var maximumClientSize: Size?

    /// The window that owns this window, or `nil` for none. Defaults to `nil`.
    ///
    /// An owned window stays above its owner, hides while its owner is minimised, and closes before its owner closes
    /// (without consulting ``Window/shouldClose()``). Attach the owner before attaching this window. Held weakly.
    public weak var owner: Window?

    /// A Boolean value indicating whether ownership tracks whichever non-tool window was most recently active. Defaults
    /// to
    /// `false`; set by ``WindowConfiguration/tool``.
    ///
    /// When enabled, this keeps shared tool windows above the active window and hides them while it is minimised. It
    /// follows attached windows that lack ``ExtendedStyle/toolWindow`` and has no owner until one is active or after
    /// all of them close. Unlike a fixed ``owner``, followed windows do not close this window when they close.
    ///
    /// Setting both this flag and ``owner`` is a programming error; ``owner`` takes precedence.
    public var isOwnedByActiveWindow = false

    /// An `.ico` file URL for the window's icon, or `nil` for the system default. Defaults to `nil`.
    ///
    /// Used in the title bar, taskbar, and Alt+Tab switcher. Loaded on attach and reloaded on DPI changes so Windows
    /// can select the closest icon size in the file. Unreadable files log a warning and keep the current icon.
    ///
    /// Grouped taskbar buttons may still show the executable's application icon instead.
    public var icon: URL?

    /// Raw PNG data for the window's icon, or `nil` for the system default. Defaults to `nil`.
    ///
    /// Rendered to the display's required icon sizes on attach and DPI changes, so a square image of at least 256 × 256
    /// pixels covers every screen cleanly. Non-square images are fitted and centred with transparent margins. Takes
    /// precedence over ``icon`` if both are set; prefer ``icon`` when you need distinct artwork per icon size. Invalid
    /// PNG data logs a warning and keeps the current icon.
    public var pngIcon: Data?

    /// Creates the default settings for an ordinary window.
    public init() {
    }
}
