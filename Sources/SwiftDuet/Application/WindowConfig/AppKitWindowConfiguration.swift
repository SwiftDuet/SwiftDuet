// MARK: - AppKitWindowConfiguration

/// The settings of a window on macOS, named after AppKit's.
///
/// The settings mirror the properties of AppKit's `NSWindow` and `NSPanel` with SwiftDuet's own types, so that a
/// configuration compiles on every platform. The defaults are those of an ordinary window. ``WindowConfiguration``'s
/// presets and modifiers change these settings for you; change them directly for what only macOS can do.
public struct AppKitWindowConfiguration: Sendable {
    /// The class of the native window.
    public enum Kind: Sendable, Hashable {
        /// An ordinary window, an `NSWindow`.
        case window

        /// A panel, an `NSPanel`: an auxiliary window, such as a palette or an inspector. Only a panel can have
        /// ``StyleMask/utilityWindow`` and ``StyleMask/hudWindow``.
        case panel
    }

    /// The elements of the window's frame, like AppKit's `NSWindow.StyleMask`.
    ///
    /// A mask without ``titled`` gives a window without a frame.
    public struct StyleMask: OptionSet, Sendable, Hashable {
        /// The window has a title bar.
        ///
        /// Without it, the window has no frame: the page fills the whole window, and the user moves the window by
        /// dragging the page's elements marked with `data-be-drag`. The window can still become the key window, and the
        /// Close and Minimize menu items still work if the mask has ``closable`` and ``miniaturizable``.
        public static let titled = StyleMask(rawValue: 1 << 0)

        /// The window has a button to close it.
        public static let closable = StyleMask(rawValue: 1 << 1)

        /// The window has a button to minimise it into the Dock.
        public static let miniaturizable = StyleMask(rawValue: 1 << 2)

        /// The user can resize the window.
        public static let resizable = StyleMask(rawValue: 1 << 3)

        /// The window has the small title bar of a utility panel. Only a ``Kind/panel`` can have it.
        public static let utilityWindow = StyleMask(rawValue: 1 << 4)

        /// The window is a HUD panel, with a dark, translucent title bar and background. Only a ``Kind/panel`` can have
        /// it; use it with ``utilityWindow``, as AppKit's HUD panels do.
        ///
        /// The page covers the HUD's background unless the webview doesn't draw its own:
        ///
        /// ```swift
        /// .tool(owner: self).appKit {
        ///     $0.styleMask.insert(.hudWindow)
        ///     $0.webViewDrawsBackground = false
        /// }
        /// ```
        public static let hudWindow = StyleMask(rawValue: 1 << 5)

        /// The bits of the mask. They are SwiftDuet's own, not AppKit's.
        public let rawValue: UInt

        /// Creates a mask from its bits.
        ///
        /// - Parameter rawValue: The bits of the mask.
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }
    }

    /// The window's level, which decides which windows it stays above, like AppKit's `NSWindow.Level`.
    public enum Level: Sendable, Hashable {
        /// The level of ordinary windows.
        case normal

        /// The level of floating windows, above ordinary windows.
        case floating
    }

    /// The colour of the window's background, behind the page, like AppKit's `NSWindow.backgroundColor`.
    public enum BackgroundColor: Sendable, Hashable {
        /// AppKit's own background for the kind of window: the window background colour, or the HUD's.
        case standard

        /// No background: where neither the page nor a visual effect draws, what is behind the window shows. Use it
        /// with ``AppKitWindowConfiguration/isOpaque`` set to `false`.
        case clear
    }

    /// A blurred, translucent material behind the page, like AppKit's `NSVisualEffectView`.
    ///
    /// The page covers the material unless the webview doesn't draw its own background, so a visual effect needs
    /// ``AppKitWindowConfiguration/webViewDrawsBackground`` set to `false`, which in turn needs the
    /// `ApplePrivateAPIs` trait:
    ///
    /// ```swift
    /// .normal.appKit {
    ///     $0.visualEffect = .init(material: .sidebar)
    ///     $0.webViewDrawsBackground = false
    /// }
    /// ```
    public struct VisualEffect: Sendable, Hashable {
        /// The look of the material, which follows the system's appearance, like AppKit's
        /// `NSVisualEffectView.Material`.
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

        /// What the material blurs, like AppKit's `NSVisualEffectView.BlendingMode`.
        public enum BlendingMode: Sendable, Hashable {
            /// What is behind the window, such as the desktop and other windows.
            case behindWindow
            /// What is behind the material inside the window.
            case withinWindow
        }

        /// When the material looks active, like AppKit's `NSVisualEffectView.State`.
        public enum State: Sendable, Hashable {
            /// Active while the window is the key window, as AppKit does by default.
            case followsWindowActiveState
            /// Always active.
            case active
            /// Always inactive.
            case inactive
        }

        /// The look of the material.
        public var material: Material

        /// What the material blurs. The default is ``BlendingMode/behindWindow``.
        public var blendingMode: BlendingMode

        /// When the material looks active. The default is ``State/followsWindowActiveState``.
        public var state: State

        /// Creates a visual effect.
        ///
        /// - Parameters:
        ///   - material: The look of the material.
        ///   - blendingMode: What the material blurs.
        ///   - state: When the material looks active.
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

    /// The class of the native window. The default is ``Kind/window``.
    public var kind = Kind.window

    /// The elements of the window's frame. The default is a title bar with all three buttons, and a window the user can
    /// resize.
    public var styleMask: StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    /// The window's level. The default is ``Level/normal``.
    public var level = Level.normal

    /// A Boolean value that indicates whether the window hides while its application isn't active. The default is
    /// `false`.
    public var hidesOnDeactivate = false

    /// A Boolean value that indicates whether a click in the window, while it's inactive, also reaches the page, like
    /// AppKit's `acceptsFirstMouse(for:)`. The default is `false`.
    ///
    /// By macOS's convention, the first click in an inactive window only activates it. With `true`, the click also
    /// presses what is under it, as it always does on Windows and Linux. ``WindowConfiguration/tool`` windows have it,
    /// like palettes.
    public var acceptsFirstMouse = false

    /// A Boolean value that indicates whether the window is opaque, like AppKit's `isOpaque`. The default is `true`.
    ///
    /// A window that isn't opaque, with a ``BackgroundColor/clear`` background, shows what is behind it wherever
    /// nothing is drawn.
    public var isOpaque = true

    /// The colour of the window's background, behind the page. The default is ``BackgroundColor/standard``.
    public var backgroundColor = BackgroundColor.standard

    /// A Boolean value that indicates whether the window has a shadow. The default is `true`.
    ///
    /// AppKit draws the shadow of a window that isn't opaque around what it draws. Turn it off for windows whose page
    /// changes shape.
    public var hasShadow = true

    /// A Boolean value that indicates whether the webview draws a background under the page, like WebKit's
    /// `drawsBackground`. The default is `true`.
    ///
    /// When it's `false`, the page shows what is behind it wherever its own CSS doesn't paint: the window's background,
    /// the HUD's, or a ``visualEffect``. The page's `html` and `body` elements mustn't have a background colour of
    /// their own.
    ///
    /// - Important: WebKit has no public interface for this on macOS, so `false` only has an effect when the
    ///   `ApplePrivateAPIs` trait of the SwiftDuet package is enabled. SwiftDuet then uses `drawsBackground` through
    ///   key-value coding, as other frameworks do, and logs a warning if a future WebKit stops accepting it. Apple may
    /// reject applications that use private APIs from the App Store. Without the trait, which is the default, the page
    /// stays opaque: `false` logs a warning in debug builds, and is ignored in release builds.
    public var webViewDrawsBackground = true

    /// A blurred, translucent material behind the page, or `nil` for none. The default is `nil`.
    ///
    /// A visual effect needs ``webViewDrawsBackground`` set to `false`, or the page covers it; that's a programming
    /// error.
    public var visualEffect: VisualEffect?

    /// The smallest size the user can give the content area, or `nil` for no minimum. The default is `nil`.
    ///
    /// Like AppKit's `contentMinSize`, the size excludes the title bar. A ``Window/size`` that is smaller is clamped to
    /// it.
    public var contentMinSize: Size?

    /// The largest size the user can give the content area, or `nil` for no maximum. The default is `nil`.
    ///
    /// Like AppKit's `contentMaxSize`, the size excludes the title bar. A ``Window/size`` that is larger is clamped to
    /// it. Where it conflicts with ``contentMinSize``, the minimum wins.
    public var contentMaxSize: Size?

    /// The window that owns this one, or `nil` for none. The default is `nil`.
    ///
    /// A window closes when its owner closes, before the owner and without being asked ``Window/shouldClose()``. The
    /// owner must be attached first. The reference is weak.
    public weak var owner: Window?

    /// Creates the settings of an ordinary window.
    public init() {
    }
}
