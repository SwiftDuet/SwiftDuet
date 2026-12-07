import Foundation

// MARK: - Win32WindowConfiguration

/// The settings of a window on Windows, named after Win32's.
///
/// The settings mirror the styles of Win32's windows with SwiftDuet's own types, so that a configuration compiles on
/// every platform. The defaults are those of an ordinary window. ``WindowConfiguration``'s presets and modifiers change
/// these settings for you; change them directly for what only Windows can do.
public struct Win32WindowConfiguration: Sendable {
    /// The elements of the window's frame, like Win32's window styles, whose names start with `WS_`.
    public struct Style: OptionSet, Sendable, Hashable {
        /// The window has a button to minimise it, like `WS_MINIMIZEBOX`.
        public static let minimizeBox = Style(rawValue: 1 << 0)

        /// The window has a button to maximise it, like `WS_MAXIMIZEBOX`. A window that the user can't resize, without
        /// ``thickFrame``, doesn't have it.
        public static let maximizeBox = Style(rawValue: 1 << 1)

        /// The user can resize the window, like `WS_THICKFRAME`.
        public static let thickFrame = Style(rawValue: 1 << 2)

        /// The window has a title bar, like `WS_CAPTION`.
        ///
        /// Without it, the window has no frame: the page fills the whole window, and the user moves the window by
        /// dragging the page's elements marked with `data-be-drag`. With ``thickFrame``, the user resizes it by its
        /// edges, where the page doesn't receive the mouse. It can still be minimised, maximised and closed.
        public static let caption = Style(rawValue: 1 << 3)

        /// The bits of the style. They are SwiftDuet's own, not Win32's.
        public let rawValue: UInt

        /// Creates a style from its bits.
        ///
        /// - Parameter rawValue: The bits of the style.
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }
    }

    /// What is special about the window, like Win32's extended window styles, whose names start with `WS_EX_`.
    public struct ExtendedStyle: OptionSet, Sendable, Hashable {
        /// The window has the small title bar of a tool window, and no button in the taskbar, like `WS_EX_TOOLWINDOW`.
        public static let toolWindow = ExtendedStyle(rawValue: 1 << 0)

        /// The window stays above the ordinary windows of every application, like `WS_EX_TOPMOST`.
        public static let topmost = ExtendedStyle(rawValue: 1 << 1)

        /// The bits of the style. They are SwiftDuet's own, not Win32's.
        public let rawValue: UInt

        /// Creates a style from its bits.
        ///
        /// - Parameter rawValue: The bits of the style.
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }
    }

    /// The elements of the window's frame. The default is all of them.
    public var style: Style = [.caption, .minimizeBox, .maximizeBox, .thickFrame]

    /// What is special about the window. The default is nothing.
    public var extendedStyle: ExtendedStyle = []

    /// A Boolean value that indicates whether the window is opaque. The default is `true`.
    ///
    /// A window that isn't shows what is behind it wherever neither the page nor the webview draws, so it also needs
    /// ``webViewDrawsBackground`` set to `false`. A window without a frame that isn't opaque has no shadow and no
    /// rounded corners either: the page decides its shape.
    public var isOpaque = true

    /// A Boolean value that indicates whether the webview draws a background under the page, unlike a WebView2 with a
    /// transparent `DefaultBackgroundColor`. The default is `true`.
    ///
    /// When it's `false`, the page shows the window's background wherever its own CSS doesn't paint. The page's `html`
    /// and `body` elements mustn't have a background colour of their own.
    public var webViewDrawsBackground = true

    /// A Boolean value that indicates whether the user can close the window. The default is `true`.
    ///
    /// When it's `false`, the close button is disabled, and so is Alt+F4. A window that the user can't minimise or
    /// maximise either has no buttons at all.
    public var isCloseEnabled = true

    /// The smallest size the user can give the client area, where the page is, or `nil` for no minimum. The default is
    /// `nil`.
    ///
    /// Unlike Win32's `ptMinTrackSize`, the size excludes the title bar and the borders. A ``Window/size`` that is
    /// smaller is clamped to it.
    public var minimumClientSize: Size?

    /// The largest size the user can give the client area, where the page is, or `nil` for no maximum. The default is
    /// `nil`.
    ///
    /// Unlike Win32's `ptMaxTrackSize`, the size excludes the title bar and the borders. A ``Window/size`` that is
    /// larger is clamped to it. Where it conflicts with ``minimumClientSize``, the minimum wins.
    public var maximumClientSize: Size?

    /// The window that owns this one, or `nil` for none. The default is `nil`.
    ///
    /// A window is always above its owner, and hidden while its owner is minimised. It closes when its owner closes,
    /// before the owner and without being asked ``Window/shouldClose()``. The owner must be attached first. The
    /// reference is weak.
    public weak var owner: Window?

    /// A Boolean value that indicates whether the window's owner is whichever of the application's other windows was
    /// active last, and changes with it. The default is `false`; ``WindowConfiguration/tool`` windows have it.
    ///
    /// The window then stays above the window the user is working in, and hides while that window is minimised, as a
    /// tool window that every window uses should. The windows it follows are the application's attached windows that
    /// aren't tool windows (``ExtendedStyle/toolWindow``); until one of them is active, or once none is left, it has no
    /// owner. Unlike an ``owner``, the windows it follows don't close it when they close.
    ///
    /// A window can't have both: setting this with an ``owner`` is a programming error, and the window keeps the owner.
    public var isOwnedByActiveWindow = false

    /// The file of the window's icon, an `.ico`, or `nil` for the system's. The default is `nil`.
    ///
    /// The icon is the one in the window's title bar, in the taskbar and where the user switches between windows with
    /// Alt+Tab. Each window can have its own. The file is read when the window is attached, and again when the window
    /// moves to a screen of another scale, so that the icon has the size that the screen needs: an icon file holds
    /// several, and the system takes the closest. A file that can't be read leaves the window with the icon it had,
    /// with a warning in the log.
    ///
    /// A taskbar button that groups the windows of the application may show the application's own icon instead, which
    /// is the one in its executable.
    public var icon: URL?

    /// The bytes of a PNG image that is the window's icon, or `nil` for the system's. The default is `nil`.
    ///
    /// The image is drawn in the sizes that the window's screen needs, whenever the window is attached or moves to a
    /// screen of another scale, so a square image of at least 256 × 256 pixels serves every screen. One that isn't
    /// square is made to fit, centred, with a transparent margin. Where the same icon is wanted in each size, an
    /// ``icon`` file is better, because it holds an image for each. If both are set, this one is used. Bytes that
    /// aren't a PNG image leave the window with the icon it had, with a warning in the log.
    public var pngIcon: Data?

    /// Creates the settings of an ordinary window.
    public init() {
    }
}
