// MARK: - AppKitWindowConfiguration

/// Window settings for macOS, named after AppKit's API.
///
/// These settings mirror AppKit's `NSWindow` and `NSPanel` properties using SwiftDuet types so a configuration compiles
/// on every platform. They default to an ordinary window. ``WindowConfiguration`` presets and modifiers update them
/// automatically; adjust them directly for macOS-specific behaviour.
public struct AppKitWindowConfiguration: Sendable {
    /// The underlying AppKit window class.
    public enum Kind: Sendable, Hashable {
        /// An ordinary `NSWindow`.
        case window

        /// An `NSPanel` auxiliary window, such as a palette or inspector. Required for ``StyleMask/utilityWindow`` and
        /// ``StyleMask/hudWindow``.
        case panel
    }

    /// Window frame elements corresponding to AppKit's `NSWindow.StyleMask`.
    ///
    /// Omitting ``titled`` produces a frameless window.
    public struct StyleMask: OptionSet, Sendable, Hashable {
        /// Includes a title bar.
        ///
        /// Without it, the window is frameless: the page fills the entire window, and the user moves the window by
        /// dragging elements marked with `data-be-drag`. The window can still become key, and Close and Minimize menu
        /// items continue to work when ``closable`` and ``miniaturizable`` are included.
        public static let titled = StyleMask(rawValue: 1 << 0)

        /// Includes a close button.
        public static let closable = StyleMask(rawValue: 1 << 1)

        /// Includes a button to minimise the window into the Dock.
        public static let miniaturizable = StyleMask(rawValue: 1 << 2)

        /// Allows the user to resize the window.
        public static let resizable = StyleMask(rawValue: 1 << 3)

        /// Gives the window the compact title bar of a utility panel. Requires ``Kind/panel``.
        public static let utilityWindow = StyleMask(rawValue: 1 << 4)

        /// Styles the window as a dark, translucent HUD panel. Requires ``Kind/panel``, and should be paired with
        /// ``utilityWindow`` as in standard AppKit HUD panels.
        ///
        /// Set ``AppKitWindowConfiguration/webViewDrawsBackground`` to `false` so the page does not cover the HUD
        /// background:
        ///
        /// ```swift
        /// .tool(owner: self).appKit {
        ///     $0.styleMask.insert(.hudWindow)
        ///     $0.webViewDrawsBackground = false
        /// }
        /// ```
        public static let hudWindow = StyleMask(rawValue: 1 << 5)

        /// SwiftDuet's internal bitmask value (not AppKit's raw bitmask).
        public let rawValue: UInt

        /// Creates a style mask from its bitmask.
        ///
        /// - Parameter rawValue: The style bitmask.
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }
    }

    /// The window level determining z-order relative to other windows, matching AppKit's `NSWindow.Level`.
    public enum Level: Sendable, Hashable {
        /// Standard level for ordinary windows.
        case normal

        /// Floating level, kept above ordinary windows.
        case floating
    }

    /// The window background colour behind the page, matching AppKit's `NSWindow.backgroundColor`.
    public enum BackgroundColor: Sendable, Hashable {
        /// AppKit's default background for the window kind (standard window background or HUD background).
        ///
        /// It shows until WebKit has drawn the page, as ``color(_:)`` does.
        case standard

        /// Transparent background: reveals whatever is behind the window wherever neither the page nor a visual effect
        /// paints. Pair with ``AppKitWindowConfiguration/isOpaque`` set to `false`.
        case clear

        /// A colour shown until WebKit draws the page, instead of the webview's white, ignoring its alpha channel.
        ///
        /// Because WebKit has no public API for the colour the webview draws before the page, a webview that draws a
        /// background stays invisible until its first page has finished loading (or failed to) and WebKit has drawn
        /// it in the shown window, and again after its web process ends, until the page that loads next is drawn; the
        /// window's background, in this colour, shows instead. Set by ``WindowConfiguration/backgroundColor(_:)``.
        case color(Color)
    }

    /// A blurred, translucent material behind the page, matching AppKit's `NSVisualEffectView`.
    ///
    /// Set ``AppKitWindowConfiguration/webViewDrawsBackground`` to `false` (which requires the `ApplePrivateAPIs`
    /// trait) so the page does not obscure the material:
    ///
    /// ```swift
    /// .normal.appKit {
    ///     $0.visualEffect = .init(material: .sidebar)
    ///     $0.webViewDrawsBackground = false
    /// }
    /// ```
    public struct VisualEffect: Sendable, Hashable {
        /// The appearance of the material, adapting to the system appearance, matching `NSVisualEffectView.Material`.
        public enum Material: Sendable, Hashable {
            /// The material of a window's title bar.
            case titlebar
            /// The material of selected content.
            case selection
            /// The material of a menu.
            case menu
            /// The material of a popover.
            case popover
            /// The material of a window's sidebar.
            case sidebar
            /// The material of an inline header or footer.
            case headerView
            /// The material of a sheet.
            case sheet
            /// The material of a window's background.
            case windowBackground
            /// The material of a HUD window.
            case hudWindow
            /// The material of a full-screen modal interface.
            case fullScreenUI
            /// The material of a tooltip.
            case toolTip
            /// The material of opaque content.
            case contentBackground
            /// The material under a window's background.
            case underWindowBackground
            /// The material under a page's background.
            case underPageBackground
        }

        /// Surface that the vibrancy effect blends with, matching `NSVisualEffectView.BlendingMode`.
        public enum BlendingMode: Sendable, Hashable {
            /// Blends with content behind the window (such as the desktop and other windows).
            case behindWindow
            /// Blends with content behind the material inside the same window.
            case withinWindow
        }

        /// Condition under which the material renders as active, matching `NSVisualEffectView.State`.
        public enum State: Sendable, Hashable {
            /// Active whenever the window is the key window, matching AppKit's default.
            case followsWindowActiveState
            /// Always active.
            case active
            /// Always inactive.
            case inactive
        }

        /// Material appearance.
        public var material: Material

        /// Surface that the material blends with. Defaults to ``BlendingMode/behindWindow``.
        public var blendingMode: BlendingMode

        /// Condition under which the material renders as active. Defaults to ``State/followsWindowActiveState``.
        public var state: State

        /// Creates a visual effect configuration.
        ///
        /// - Parameters:
        ///   - material: The material appearance.
        ///   - blendingMode: What the material blends with.
        ///   - state: When the material renders as active.
        public init(
            material: Material,
            blendingMode: BlendingMode = .behindWindow,
            state: State = .followsWindowActiveState
        ) {
            self.material = material
            self.blendingMode = blendingMode
            self.state = state
        }
    }

    /// The underlying AppKit window class. Defaults to ``Kind/window``.
    public var kind = Kind.window

    /// The window frame elements. Defaults to a resizable titled window with close and minimise buttons.
    public var styleMask: StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    /// The window level. Defaults to ``Level/normal``.
    public var level = Level.normal

    /// A Boolean value indicating whether the window hides when its application is deactivated. Defaults to `false`.
    public var hidesOnDeactivate = false

    /// A Boolean value indicating whether clicking an inactive window delivers the click to the page, matching AppKit's
    /// `acceptsFirstMouse(for:)`. Defaults to `false`.
    ///
    /// By default on macOS, the first click in an inactive window only activates it. When `true`, the click also
    /// interacts with the page (matching Windows and Linux behaviour), which is enabled for
    /// ``WindowConfiguration/tool`` windows.
    public var acceptsFirstMouse = false

    /// A Boolean value indicating whether the window is opaque, matching AppKit's `isOpaque`. Defaults to `true`.
    ///
    /// A non-opaque window with a ``BackgroundColor/clear`` background reveals whatever is behind it wherever nothing
    /// is drawn.
    public var isOpaque = true

    /// The background colour behind the page. Defaults to ``BackgroundColor/standard``.
    public var backgroundColor = BackgroundColor.standard

    /// A Boolean value indicating whether the window has a shadow. Defaults to `true`.
    ///
    /// AppKit computes shadows for non-opaque windows from their drawn content; disable this for windows whose page
    /// changes shape dynamically.
    public var hasShadow = true

    /// A Boolean value indicating whether the webview draws a background behind the page, matching WebKit's
    /// `drawsBackground`. Defaults to `true`.
    ///
    /// When `false`, whatever sits behind the webview (the window background, HUD material, or ``visualEffect``) shows
    /// through wherever the page's CSS does not paint. The page's `html` and `body` elements must have transparent
    /// backgrounds.
    ///
    /// - Important: Because WebKit exposes no public API for this on macOS, `false` only takes effect when the
    ///   `ApplePrivateAPIs` trait of SwiftDuet is enabled. SwiftDuet sets `drawsBackground` via key-value coding and
    ///   logs a warning if a future WebKit rejects it. Note that Apple may reject App Store builds using private APIs.
    /// Without the trait, `false` logs a warning in debug builds and is ignored in release builds.
    public var webViewDrawsBackground = true

    /// A Boolean value indicating whether Safari's Web Inspector can inspect the page, matching `WKWebView`'s
    /// `isInspectable`. Defaults to `true` in debug builds and `false` in release builds.
    ///
    /// When `true`, the page appears in Safari's Develop menu, under this Mac, from which Web Inspector opens on it.
    /// Safari shows the Develop menu once Show features for web developers is on in its Advanced settings.
    ///
    /// - Note: `isInspectable` needs macOS 13.3 or later. On earlier versions, this setting has no effect.
    public var webViewIsInspectable = isDebugBuild

    /// A Boolean value indicating whether files and non-file images dropped on `data-be-drop` elements reach the
    /// window. Defaults to `false`.
    ///
    /// When `true`, the webview intercepts external drags carrying files or an image before WebKit sees them,
    /// delivering them to ``Window/didDropFiles(_:on:)`` or ``Window/didDropImage(_:type:on:)``. The page highlights
    /// the zone under the pointer with `data-be-drop-active`, but receives no HTML5 `dragenter`, `dragover` or `drop`
    /// events for intercepted drags. Other drags—such as text or elements of the page—behave as before.
    public var webViewAcceptsFileDrops = false

    /// A blurred, translucent material behind the page, or `nil` for none. The default is `nil`.
    ///
    /// A visual effect needs ``webViewDrawsBackground`` set to `false`, or the page covers it; that's a programming
    /// error.
    public var visualEffect: VisualEffect?

    /// The minimum content area size the user can resize to, or `nil` for no minimum. Defaults to `nil`.
    ///
    /// Matching AppKit's `contentMinSize`, this excludes the title bar. Smaller ``Window/size`` values are clamped to
    /// this minimum.
    public var contentMinSize: Size?

    /// The maximum content area size the user can resize to, or `nil` for no maximum. Defaults to `nil`.
    ///
    /// Matching AppKit's `contentMaxSize`, this excludes the title bar. Larger ``Window/size`` values are clamped to
    /// this maximum. If this conflicts with ``contentMinSize``, the minimum takes precedence.
    public var contentMaxSize: Size?

    /// The window that owns this window, or `nil` for none. Defaults to `nil`.
    ///
    /// An owned window closes before its owner closes without consulting ``Window/shouldClose()``. Attach the owner
    /// before attaching this window. Held weakly.
    public weak var owner: Window?

    /// Creates the default settings for an ordinary window.
    public init() {
    }
}
