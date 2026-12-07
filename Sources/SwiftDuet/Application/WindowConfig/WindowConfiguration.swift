import Foundation

// MARK: - WindowConfiguration

/// The kind of window a ``Window`` is, described separately for each platform.
///
/// A configuration says what the native window looks like and how it behaves: its frame and buttons, the limits of its
/// size, whether it floats above other windows, and which window owns it. Windows work differently on each platform, so
/// the configuration has no settings that claim to mean the same everywhere. It holds one set of settings per platform
/// instead, named after that platform's own API: ``appKit`` for macOS, ``win32`` for Windows and ``gtk`` for Linux.
/// Only the settings of the platform the application runs on are used, so one configuration describes the window
/// everywhere and compiles everywhere.
///
/// You rarely fill in a configuration setting by setting. Start from a preset, such as ``normal``, ``tool`` or
/// ``tool(owner:hud:)``, which give windows that look alike on every platform, and refine it with modifiers. Each
/// modifier returns a changed copy, and changes the settings of every platform that can do what it asks; the others
/// keep theirs.
///
/// ```swift
/// final class InspectorWindow: Window {
///     init(owner: Window) {
///         super.init(
///             title: "Inspector",
///             configuration: .tool(owner: owner).minimumSize(Size(width: 200, height: 300))
///         )
///     }
/// }
/// ```
///
/// To change a setting that only one platform has, use the modifier named after that platform:
///
/// ```swift
/// let configuration = WindowConfiguration.normal.appKit { $0.hidesOnDeactivate = true }
/// ```
///
/// A window receives its configuration in its initializer and keeps it for its whole life.
public struct WindowConfiguration: Sendable {
    /// The settings used on macOS.
    public var appKit: AppKitWindowConfiguration

    /// The settings used on Windows.
    public var win32: Win32WindowConfiguration

    /// The settings used on Linux.
    public var gtk: GTK4WindowConfiguration

    /// Creates a configuration from each platform's settings.
    ///
    /// Each platform's settings default to those of an ordinary window, as in ``normal``.
    ///
    /// - Parameters:
    ///   - appKit: The settings used on macOS.
    ///   - win32: The settings used on Windows.
    ///   - gtk: The settings used on Linux.
    public init(
        appKit: AppKitWindowConfiguration = AppKitWindowConfiguration(),
        win32: Win32WindowConfiguration = Win32WindowConfiguration(),
        gtk: GTK4WindowConfiguration = GTK4WindowConfiguration()
    ) {
        self.appKit = appKit
        self.win32 = win32
        self.gtk = gtk
    }

    // MARK: Presets

    /// An ordinary window, such as an application's main window or a document's.
    ///
    /// The window has a title bar with buttons to close, minimise and maximise it, the user can resize it, and its size
    /// has no limits. It's the configuration a ``Window`` gets when none is given.
    public static let normal = WindowConfiguration()

    /// A tool window of the application, such as a palette that every document uses.
    ///
    /// A tool window stays above the application's other windows and can't be minimised. This one belongs to the
    /// application rather than to a window, so closing windows never closes it: it lives until it's closed, or until
    /// the application terminates. Tool windows don't keep the application running: with
    /// ``Desktop/terminatesAfterLastWindowClosed``, the application terminates when its last other window closes,
    /// and they close with it. For a tool window that belongs to one window, such as the inspector of a document, use
    /// ``tool(owner:hud:)``; for a HUD panel on macOS, ``tool(hud:)``.
    ///
    /// On macOS, the window is a utility panel (`NSPanel`) with a small title bar, at the floating level, and it hides
    /// while the application isn't active. A click in it while it's inactive also reaches the page. On Windows, it has
    /// a small title bar and no button in the taskbar, and its owner is whichever of the application's other windows
    /// was active last (``Win32WindowConfiguration/isOwnedByActiveWindow``): it stays above the window the user is
    /// working in, and hides while that window is minimised. On Linux, it's transient for that window
    /// (``GTK4WindowConfiguration/isTransientForActiveWindow``), which GTK keeps it above.
    ///
    /// ```swift
    /// let palette = PaletteWindow(configuration: .tool.closable(false))
    /// Desktop.shared.attach(palette)
    /// ```
    public static let tool = WindowConfiguration.tool(hud: false)

    /// A tool window of the application that is, or isn't, a HUD panel on macOS.
    ///
    /// It's a ``tool`` window. With `hud` set to `true`, on macOS, the window is a HUD panel, with a dark, translucent
    /// title bar and background (``AppKitWindowConfiguration/StyleMask/hudWindow``), and its page has no background of
    /// its own (``AppKitWindowConfiguration/webViewDrawsBackground``), so the HUD's shows wherever the page's CSS
    /// doesn't paint. The page's `html` and `body` elements mustn't have a background colour of their own. The other
    /// platforms have no HUD windows, and their settings are those of a ``tool`` window.
    ///
    /// ```swift
    /// let palette = PaletteWindow(configuration: .tool(hud: true).closable(false))
    /// ```
    ///
    /// - Important: On macOS, the page only loses its background when the `ApplePrivateAPIs` trait of the SwiftDuet
    /// package is enabled, as with ``transparent(_:)``. Without it, the HUD panel shows an opaque page, with a warning
    /// in the log in debug builds.
    ///
    /// - Parameter hud: Whether the window is a HUD panel on macOS.
    /// - Returns: The configuration of a tool window of the application.
    public static func tool(hud: Bool) -> WindowConfiguration {
        normal.appKit { settings in
            settings.kind = .panel
            settings.styleMask = [.titled, .closable, .resizable, .utilityWindow]
            settings.level = .floating
            settings.hidesOnDeactivate = true
            settings.acceptsFirstMouse = true
            if hud {
                settings.styleMask.insert(.hudWindow)
                settings.webViewDrawsBackground = false
            }
        }.win32 { settings in
            settings.style = [.caption, .thickFrame]
            settings.extendedStyle = .toolWindow
            settings.isOwnedByActiveWindow = true
        }.gtk { $0.isTransientForActiveWindow = true }
    }

    /// A tool window that belongs to another window, such as the inspector of a document.
    ///
    /// It's a ``tool`` window that closes when its owner closes: before the owner, with ``Window/close()``, so it isn't
    /// asked ``Window/shouldClose()``. Attach the owner first; attaching a tool window whose owner isn't attached is a
    /// programming error.
    ///
    /// On macOS, the window is the same panel as a ``tool`` window, above all the application's windows, and with
    /// `hud` set to `true`, the same HUD panel as a ``tool(hud:)`` window. On Windows, its owner is always `owner`, so
    /// it stays above that window only, and hides while it's minimised. On Linux, `owner` is its transient parent.
    ///
    /// ```swift
    /// let inspector = InspectorWindow(configuration: .tool(owner: documentWindow).closable(false))
    /// let controls = ControlsWindow(configuration: .tool(owner: playerWindow, hud: true))
    /// ```
    ///
    /// - Parameters:
    ///   - owner: The window the tool window belongs to. The configuration holds it with a weak reference.
    ///   - hud: Whether the window is a HUD panel on macOS, whose page has no background of its own. The default is
    ///     `false`.
    /// - Returns: The configuration of a tool window owned by `owner`.
    public static func tool(owner: Window, hud: Bool = false) -> WindowConfiguration {
        tool(hud: hud).appKit { $0.owner = owner }.win32 { settings in
            settings.owner = owner
            settings.isOwnedByActiveWindow = false
        }.gtk { settings in
            settings.transientFor = owner
            settings.isTransientForActiveWindow = false
        }
    }

    // MARK: Modifiers

    /// Returns a copy in which the window's content area can't be smaller than the given size.
    ///
    /// The user can't make the content area smaller, and a ``Window/size`` that is smaller is clamped to it. Where the
    /// minimum and the maximum conflict, the minimum wins.
    ///
    /// On macOS, this sets ``AppKitWindowConfiguration/contentMinSize``; on Windows,
    /// ``Win32WindowConfiguration/minimumClientSize``; on Linux, ``GTK4WindowConfiguration/minimumContentSize``.
    ///
    /// - Parameter size: The smallest size of the content area, or `nil` for no minimum.
    /// - Returns: The changed configuration.
    public func minimumSize(_ size: Size?) -> WindowConfiguration {
        appKit { $0.contentMinSize = size }.win32 { $0.minimumClientSize = size }.gtk { $0.minimumContentSize = size }
    }

    /// Returns a copy in which the window's content area can't be larger than the given size.
    ///
    /// The user can't make the content area larger, and a ``Window/size`` that is larger is clamped to it. A window
    /// sized to fit its page isn't made larger either.
    ///
    /// On macOS, this sets ``AppKitWindowConfiguration/contentMaxSize``; on Windows,
    /// ``Win32WindowConfiguration/maximumClientSize``; on Linux, ``GTK4WindowConfiguration/maximumContentSize``, which
    /// GTK 4 can't impose on the user.
    ///
    /// - Parameter size: The largest size of the content area, or `nil` for no maximum.
    /// - Returns: The changed configuration.
    public func maximumSize(_ size: Size?) -> WindowConfiguration {
        appKit { $0.contentMaxSize = size }.win32 { $0.maximumClientSize = size }.gtk { $0.maximumContentSize = size }
    }

    /// Returns a copy in which the user can, or can't, resize the window.
    ///
    /// The window's code can always change its ``Window/size``.
    ///
    /// On macOS, this adds or removes ``AppKitWindowConfiguration/StyleMask/resizable``; on Windows,
    /// ``Win32WindowConfiguration/Style/thickFrame``. On Linux, it sets ``GTK4WindowConfiguration/isResizable``.
    ///
    /// - Parameter isResizable: Whether the user can resize the window.
    /// - Returns: The changed configuration.
    public func resizable(_ isResizable: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.resizable, isResizable) }
            .win32 { $0.style.set(.thickFrame, isResizable) }
            .gtk { $0.isResizable = isResizable }
    }

    /// Returns a copy in which the window has, or hasn't, a button to minimise it.
    ///
    /// On macOS, this adds or removes ``AppKitWindowConfiguration/StyleMask/miniaturizable``; on Windows,
    /// ``Win32WindowConfiguration/Style/minimizeBox``. GTK 4 has no window without a button to minimise it, so on
    /// Linux it changes nothing.
    ///
    /// - Parameter isMinimizable: Whether the user can minimise the window.
    /// - Returns: The changed configuration.
    public func minimizable(_ isMinimizable: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.miniaturizable, isMinimizable) }.win32 { $0.style.set(.minimizeBox, isMinimizable) }
    }

    /// Returns a copy in which the window has, or hasn't, a button to close it.
    ///
    /// Without it, the user can't close the window, but its code still can, with ``Window/close()``.
    ///
    /// On macOS, this adds or removes ``AppKitWindowConfiguration/StyleMask/closable``, which also turns off ⌘W for the
    /// window. On Windows, it sets ``Win32WindowConfiguration/isCloseEnabled``; on Linux,
    /// ``GTK4WindowConfiguration/isDeletable``.
    ///
    /// - Parameter isClosable: Whether the user can close the window.
    /// - Returns: The changed configuration.
    public func closable(_ isClosable: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.closable, isClosable) }
            .win32 { $0.isCloseEnabled = isClosable }
            .gtk { $0.isDeletable = isClosable }
    }

    /// Returns a copy in which the window floats, or doesn't, above ordinary windows.
    ///
    /// On macOS, this sets ``AppKitWindowConfiguration/level`` to ``AppKitWindowConfiguration/Level/floating`` or
    /// ``AppKitWindowConfiguration/Level/normal``. A floating window stays above the ordinary windows of every
    /// application, unless it hides while its application isn't active, as ``tool`` windows do. On Windows, this adds
    /// or removes ``Win32WindowConfiguration/ExtendedStyle/topmost``. GTK 4 has no windows that float, so on Linux it
    /// changes nothing; a ``tool`` window stays above the window the user works in instead.
    ///
    /// - Parameter isFloating: Whether the window floats above ordinary windows.
    /// - Returns: The changed configuration.
    public func floating(_ isFloating: Bool) -> WindowConfiguration {
        appKit { $0.level = isFloating ? .floating : .normal }.win32 { $0.extendedStyle.set(.topmost, isFloating) }
    }

    /// Returns a copy in which the window and its page have, or haven't, a background of their own.
    ///
    /// In a transparent window, what is behind the window shows wherever the page's CSS doesn't paint, so the page
    /// decides the window's shape and colours. The page's `html` and `body` elements mustn't have a background colour
    /// of their own. Transparency is often used with ``frameless(_:)``:
    ///
    /// ```swift
    /// configuration: .normal.frameless(true).transparent(true)
    /// ```
    ///
    /// On macOS, this sets ``AppKitWindowConfiguration/webViewDrawsBackground`` and
    /// ``AppKitWindowConfiguration/isOpaque`` to `false`, and ``AppKitWindowConfiguration/backgroundColor`` to
    /// ``AppKitWindowConfiguration/BackgroundColor/clear``; or back to their defaults. On Windows, it sets
    /// ``Win32WindowConfiguration/webViewDrawsBackground`` and ``Win32WindowConfiguration/isOpaque`` likewise, and on
    /// Linux, ``GTK4WindowConfiguration/webViewDrawsBackground`` and ``GTK4WindowConfiguration/isOpaque``.
    ///
    /// - Important: On macOS, the page only becomes transparent when the `ApplePrivateAPIs` trait of the SwiftDuet
    /// package is enabled, because WebKit has no public interface for it, and Apple may reject applications that use
    /// private APIs from the App Store. Without the trait, which is the default, the page stays opaque, with a warning
    /// in the log in debug builds. Enable it where your package depends on SwiftDuet:
    ///
    ///   ```swift
    ///   .package(url: "https://github.com/SwiftDuet/SwiftDuet.git", branch: "main", traits: ["ApplePrivateAPIs"])
    ///   ```
    ///
    /// - Parameter isTransparent: Whether the window and its page are transparent.
    /// - Returns: The changed configuration.
    public func transparent(_ isTransparent: Bool) -> WindowConfiguration {
        appKit {
            $0.webViewDrawsBackground = !isTransparent
            $0.isOpaque = !isTransparent
            $0.backgroundColor = isTransparent ? .clear : .standard
        }.win32 {
            $0.webViewDrawsBackground = !isTransparent
            $0.isOpaque = !isTransparent
        }.gtk {
            $0.webViewDrawsBackground = !isTransparent
            $0.isOpaque = !isTransparent
        }
    }

    /// Returns a copy in which the window has, or hasn't, a frame with a title bar.
    ///
    /// A window without a frame shows only its page. The user moves it by dragging the page's elements marked with the
    /// `data-be-drag` attribute, and double-clicking them does what double-clicking a title bar does:
    ///
    /// ```html
    /// <header data-be-drag>
    ///   <h1>Notes</h1>
    ///   <button>Close</button>   <!-- buttons, links and fields never drag the window -->
    /// </header>
    /// ```
    ///
    /// On macOS, this adds or removes ``AppKitWindowConfiguration/StyleMask/titled``; on Windows,
    /// ``Win32WindowConfiguration/Style/caption``. On Linux, it sets ``GTK4WindowConfiguration/isDecorated``, and the
    /// window has no edges to resize it by.
    ///
    /// - Parameter isFrameless: Whether the window has no frame.
    /// - Returns: The changed configuration.
    public func frameless(_ isFrameless: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.titled, !isFrameless) }
            .win32 { $0.style.set(.caption, !isFrameless) }
            .gtk { $0.isDecorated = !isFrameless }
    }

    /// Returns a copy in which the window has an icon of its own, from the bytes of a PNG image.
    ///
    /// The image can come from memory, so it needs no file: it can be a resource compiled into the application, or one
    /// drawn when the window is made. Each window can have its own icon, so a window that is different from the others,
    /// such as a document's or a tool's, can say so. The system draws the image in the size that each screen needs, so
    /// a square image of at least 256 × 256 pixels is enough for all of them.
    ///
    /// ```swift
    /// let png = try Data(contentsOf: Bundle.module.url(forResource: "Inspector", withExtension: "png")!)
    /// configuration: .tool(owner: owner).icon(png: png)
    /// ```
    ///
    /// The PNG format is the one that Windows and Linux share. On Windows, this sets
    /// ``Win32WindowConfiguration/pngIcon``, which takes the place of an `.ico` file given in
    /// ``Win32WindowConfiguration/icon``; on Linux, ``GTK4WindowConfiguration/pngIcon``. On macOS, the icon
    /// of the application is the one in the Dock and in the application switcher, and no window has another. Bytes that
    /// aren't a PNG image are reported when the window is attached, and the window keeps the system's icon.
    ///
    /// - Parameter png: The bytes of a PNG image.
    /// - Returns: The changed configuration.
    public func icon(png: Data) -> WindowConfiguration {
        win32 { $0.pngIcon = png }.gtk { $0.pngIcon = png }
    }

    /// Returns a copy in which the window has an icon of its own, from a PNG file.
    ///
    /// This is a convenience for ``icon(png:)-(Data)``: it reads the file now, and the configuration keeps its bytes,
    /// so the file may change or go away afterwards. A file that can't be read is reported in the log, and the
    /// configuration is returned as it was.
    ///
    /// ```swift
    /// let png = Bundle.module.url(forResource: "Inspector", withExtension: "png")!
    /// configuration: .tool(owner: owner).icon(png: png)
    /// ```
    ///
    /// - Parameter png: The URL of a PNG file.
    /// - Returns: The changed configuration.
    public func icon(png: URL) -> WindowConfiguration {
        do {
            return try icon(png: Data(contentsOf: png))
        }
        catch {
            SDLogger.swiftDuet.warning("The icon in \(png.path(percentEncoded: false)) can't be read: \(error)")
            return self
        }
    }

    /// Returns a copy with the settings used on macOS changed by the given closure.
    ///
    /// Use this modifier for settings that only macOS has:
    ///
    /// ```swift
    /// let configuration = WindowConfiguration.normal.appKit { $0.hidesOnDeactivate = true }
    /// ```
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed configuration.
    public func appKit(_ change: (inout AppKitWindowConfiguration) -> Void) -> WindowConfiguration {
        var configuration = self
        change(&configuration.appKit)
        return configuration
    }

    /// Returns a copy with the settings used on Windows changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed configuration.
    public func win32(_ change: (inout Win32WindowConfiguration) -> Void) -> WindowConfiguration {
        var configuration = self
        change(&configuration.win32)
        return configuration
    }

    /// Returns a copy with the settings used on Linux changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed configuration.
    public func gtk(_ change: (inout GTK4WindowConfiguration) -> Void) -> WindowConfiguration {
        var configuration = self
        change(&configuration.gtk)
        return configuration
    }
}
