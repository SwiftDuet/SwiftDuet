import Foundation

// MARK: - GTK4WindowConfiguration

/// The settings of a window on Linux, named after GTK 4's.
///
/// The settings mirror the properties of GTK 4's windows. The defaults are those of an ordinary window.
/// ``WindowConfiguration``'s presets and modifiers change these settings for you; change them directly for what only
/// Linux can do.
///
/// GTK 4 has no button to minimise that a window can leave out, and no level that floats above other windows, so
/// ``WindowConfiguration/minimizable(_:)`` and ``WindowConfiguration/floating(_:)`` don't change these settings.
public struct GTK4WindowConfiguration: Sendable {
    /// A Boolean value that indicates whether the user can resize the window, like GTK's `resizable`. The default is
    /// `true`.
    ///
    /// The window's code can always change its ``Window/size``. ``WindowConfiguration/resizable(_:)`` sets it.
    public var isResizable = true

    /// A Boolean value that indicates whether the window has a button to close it, like GTK's `deletable`. The default
    /// is `true`.
    ///
    /// When it's `false`, the user can't close the window from its title bar or with the desktop's shortcut, but its
    /// code still can, with ``Window/close()``. ``WindowConfiguration/closable(_:)`` sets it.
    public var isDeletable = true

    /// A Boolean value that indicates whether the window has a frame with a title bar, like GTK's `decorated`. The
    /// default is `true`.
    ///
    /// Without it, the page fills the whole window, and the user moves the window by dragging the page's elements
    /// marked with `data-be-drag`; the window has no edges to resize it by. ``WindowConfiguration/frameless(_:)`` sets
    /// it.
    public var isDecorated = true

    /// A Boolean value that indicates whether the window draws its background. The default is `true`.
    ///
    /// A window that doesn't shows what is behind it wherever neither the page nor the webview draws, so it also needs
    /// ``webViewDrawsBackground`` set to `false`. ``WindowConfiguration/transparent(_:)`` sets both.
    public var isOpaque = true

    /// A Boolean value that indicates whether the webview draws a background under the page, unlike a WebKitGTK webview
    /// with a transparent background colour. The default is `true`.
    ///
    /// When it's `false`, the page shows the window's background wherever its own CSS doesn't paint. The page's `html`
    /// and `body` elements mustn't have a background colour of their own.
    public var webViewDrawsBackground = true

    /// The smallest size of the content area, or `nil` for no minimum.
    ///
    /// It's the size request of the webview, which GTK keeps the window from going below. A smaller ``Window/size`` is
    /// clamped to it. ``WindowConfiguration/minimumSize(_:)`` sets it.
    public var minimumContentSize: Size?

    /// The largest size of the content area, or `nil` for no maximum.
    ///
    /// GTK 4 has no maximum size, so the user can still make the window larger: only ``Window/size`` and a window
    /// fitted to its page are kept within it. ``WindowConfiguration/maximumSize(_:)`` sets it.
    public var maximumContentSize: Size?

    /// The window's transient parent, or `nil` for none.
    ///
    /// GTK keeps a transient window above its parent, and SwiftDuet closes it, first and without asking
    /// ``Window/shouldClose()``, when the parent closes. The parent must be attached before the window.
    /// ``WindowConfiguration/tool(owner:hud:)`` sets it.
    public weak var transientFor: Window?

    /// Whether the window's transient parent is the window activated last among the others that aren't tool windows,
    /// and changes as the user moves between windows. `false` by default; ``WindowConfiguration/tool`` sets it.
    ///
    /// GTK keeps a window above another only if it's transient for it, so the application's tool windows follow the
    /// window the user works in. It's ignored when ``transientFor`` is set.
    public var isTransientForActiveWindow = false

    /// The bytes of a PNG image that is the window's icon, or `nil` for the system's. The default is `nil`.
    ///
    /// The image is decoded into a texture of GDK's when the window is attached, and given to the desktop as the
    /// window's icon, which it draws in the size it needs, so a square image of at least 256 × 256 pixels serves every
    /// size. The desktop may show the application's icon instead, from its `.desktop` file, as GNOME does where its
    /// compositor doesn't take a window's own. Bytes that aren't a PNG image leave the window with the system's icon,
    /// with a warning in the log. ``WindowConfiguration/icon(png:)-(Data)`` sets it.
    public var pngIcon: Data?

    /// Creates the settings of an ordinary window.
    public init() {
    }
}
