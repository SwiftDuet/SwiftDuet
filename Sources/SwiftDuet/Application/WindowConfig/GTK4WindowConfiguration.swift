import Foundation

// MARK: - GTK4WindowConfiguration

/// Window settings for Linux, named after GTK 4's API.
///
/// These settings mirror GTK 4 window properties and default to an ordinary window. ``WindowConfiguration`` presets and
/// modifiers update them automatically; adjust them directly for Linux-specific behaviour.
///
/// GTK 4 has no option to omit the minimise button or float above all other windows, so
/// ``WindowConfiguration/minimizable(_:)`` and ``WindowConfiguration/floating(_:)`` have no effect on Linux.
public struct GTK4WindowConfiguration: Sendable {
    /// A Boolean value indicating whether the user can resize the window, matching GTK's `resizable`. Defaults to
    /// `true`.
    ///
    /// Programmatic updates to ``Window/size`` are always allowed. Set via ``WindowConfiguration/resizable(_:)``.
    public var isResizable = true

    /// A Boolean value indicating whether the window has a close button, matching GTK's `deletable`. Defaults to
    /// `true`.
    ///
    /// When `false`, the user cannot close the window from its title bar or system shortcut, though code can still call
    /// ``Window/close()``. Set via ``WindowConfiguration/closable(_:)``.
    public var isDeletable = true

    /// A Boolean value indicating whether the window has a frame and title bar, matching GTK's `decorated`. Defaults to
    /// `true`.
    ///
    /// When `false`, the page fills the entire window, the user moves the window by dragging elements marked with
    /// `data-be-drag`, and if ``isResizable`` is `true`, the window resizes by its edges (where the page receives no
    /// mouse events within 5 points). Set via ``WindowConfiguration/frameless(_:)``.
    public var isDecorated = true

    /// A Boolean value indicating whether the window draws its own background. Defaults to `true`.
    ///
    /// A transparent window reveals whatever is behind it wherever neither the page nor the webview paints, so
    /// ``webViewDrawsBackground`` must also be `false`. ``WindowConfiguration/transparent(_:)`` sets both.
    public var isOpaque = true

    /// A Boolean value indicating whether the webview draws a background behind the page, unlike a WebKitGTK webview
    /// with a transparent background colour. Defaults to `true`.
    ///
    /// When `false`, the window background shows through wherever the page's CSS does not paint; the page's `html` and
    /// `body` elements must have transparent backgrounds.
    public var webViewDrawsBackground = true

    /// A Boolean value indicating whether the user can open WebKit's Web Inspector, matching WebKitGTK's
    /// `enable-developer-extras` setting. Defaults to `true` in debug builds and `false` in release builds.
    ///
    /// When `true`, Inspect Element in the page's context menu opens Web Inspector on the page.
    public var webViewIsInspectable = isDebugBuild

    /// A Boolean value indicating whether files dropped on the page reach the window's
    /// ``Window/didDropFiles(_:on:)``, through the page's elements marked with `data-be-drop`. Defaults to `false`.
    ///
    /// When `true`, the window takes a drag from another application that carries files, or an image, which
    /// ``Window/didDropImage(_:type:on:)`` receives, itself, before WebKitGTK: the page highlights the drop zone under
    /// the pointer, but no longer receives HTML5 `dragenter`, `dragover` or `drop` events for such a drag. Other drags,
    /// such as text or an element of the page, reach the page as before.
    public var webViewAcceptsFileDrops = false

    /// The colour shown until the page paints, instead of white, or `nil` for the system default. Defaults to `nil`.
    ///
    /// Paints the window behind the webview, and becomes the webview's background colour, which also shows wherever a
    /// loaded page's CSS does not paint. The alpha channel is ignored. Has no effect on a window that isn't opaque
    /// (``isOpaque``), nor on the webview when ``webViewDrawsBackground`` is `false`. Set by
    /// ``WindowConfiguration/backgroundColor(_:)``.
    public var backgroundColor: Color?

    /// The minimum size of the content area, or `nil` for no minimum.
    ///
    /// This maps to the webview's size request, preventing GTK from shrinking the window below it. Smaller
    /// ``Window/size`` values are clamped to this minimum. Set via ``WindowConfiguration/minimumSize(_:)``.
    public var minimumContentSize: Size?

    /// The maximum size of the content area, or `nil` for no maximum.
    ///
    /// Because GTK 4 does not enforce a maximum window size, the user can still drag it larger; only programmatic
    /// ``Window/size`` changes and fit-to-content sizing respect it. Set via ``WindowConfiguration/maximumSize(_:)``.
    public var maximumContentSize: Size?

    /// The window's transient parent, or `nil` for none.
    ///
    /// GTK keeps a transient window above its parent, and SwiftDuet closes it first (without consulting
    /// ``Window/shouldClose()``) when the parent closes. Attach the parent before attaching this window. Set via
    /// ``WindowConfiguration/tool(owner:hud:)``.
    public weak var transientFor: Window?

    /// Whether the transient parent tracks whichever non-tool window was most recently active. Defaults to `false`; set
    /// by ``WindowConfiguration/tool``.
    ///
    /// Because GTK keeps a window above another only via transient-for relationships, this keeps shared tool windows
    /// above the window the user is working in. Ignored when ``transientFor`` is set.
    public var isTransientForActiveWindow = false

    /// Raw PNG data for the window's icon, or `nil` to use the system default. Defaults to `nil`.
    ///
    /// The PNG is decoded into a GDK texture when the window attaches and supplied to the desktop as the window icon,
    /// so a square image of at least 256 × 256 pixels covers every size cleanly. Desktops such as GNOME may instead use
    /// the application icon from its `.desktop` file when the compositor ignores per-window icons. Invalid PNG data
    /// logs a warning and falls back to the system default. Set via ``WindowConfiguration/icon(png:)-(Data)``.
    public var pngIcon: Data?

    /// Creates the default settings for an ordinary window.
    public init() {
    }
}
