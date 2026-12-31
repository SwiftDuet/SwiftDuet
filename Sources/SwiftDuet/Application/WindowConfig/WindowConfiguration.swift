import Foundation

// MARK: - WindowConfiguration

/// Platform-specific appearance and behaviour settings for a ``Window``.
///
/// Because windowing behaves differently across platforms, `WindowConfiguration` stores one settings struct per
/// platform—``appKit`` for macOS, ``win32`` for Windows, and ``gtk`` for Linux—named after that platform's native API.
/// Only the current platform's settings are applied at runtime, while the single configuration compiles everywhere.
///
/// Start from a preset such as ``normal``, ``tool``, or ``tool(owner:hud:)`` and refine it with modifiers. Each
/// modifier returns an updated copy affecting every platform that supports the behaviour:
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
/// Use platform modifiers such as ``appKit(_:)`` for platform-specific settings:
///
/// ```swift
/// let configuration = WindowConfiguration.normal.appKit { $0.hidesOnDeactivate = true }
/// ```
///
/// A window reads its configuration at initialisation and retains it for its lifetime.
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

    /// An ordinary window, such as a main or document window.
    ///
    /// Has a title bar with close, minimise, and maximise buttons, is user-resizable, and has no size limits. Used as
    /// the default configuration for ``Window``.
    public static let normal = WindowConfiguration()

    /// A shared application-wide tool window, such as a palette used across documents.
    ///
    /// Tool windows stay above ordinary windows and cannot be minimised. Because this preset belongs to the application
    /// rather than a specific window, it remains open until explicitly closed or until the application terminates. Tool
    /// windows do not keep the application alive when ``Desktop/terminatesAfterLastWindowClosed`` is `true`—they close
    /// automatically when the last non-tool window closes. Use ``tool(owner:hud:)`` for a tool window owned by a
    /// specific window, or ``tool(hud:)`` for a macOS HUD panel.
    ///
    /// On macOS, this creates a floating `NSPanel` utility window that hides on deactivation and accepts clicks while
    /// inactive. On Windows, it creates a taskbar-omitted tool window tracking the most recently active non-tool window
    /// (``Win32WindowConfiguration/isOwnedByActiveWindow``). On Linux, it sets
    /// ``GTK4WindowConfiguration/isTransientForActiveWindow`` so GTK keeps it above the active window.
    ///
    /// ```swift
    /// let palette = PaletteWindow(configuration: .tool.closable(false))
    /// Desktop.shared.attach(palette)
    /// ```
    public static let tool = WindowConfiguration.tool(hud: false)

    /// An application-wide tool window, optionally styled as a HUD panel on macOS.
    ///
    /// Behaves like ``tool``. When `hud` is `true`, macOS renders it as a dark, translucent HUD panel
    /// (``AppKitWindowConfiguration/StyleMask/hudWindow``) with a transparent webview background
    /// (``AppKitWindowConfiguration/webViewDrawsBackground``), so `html` and `body` elements must have transparent
    /// backgrounds. Other platforms use standard ``tool`` settings.
    ///
    /// ```swift
    /// let palette = PaletteWindow(configuration: .tool(hud: true).closable(false))
    /// ```
    ///
    /// - Important: On macOS, webview background transparency requires the `ApplePrivateAPIs` package trait (just like
    ///   ``transparent(_:)``). Without it, the page remains opaque and a warning is logged in debug builds.
    ///
    /// - Parameter hud: Whether to style the window as a HUD panel on macOS.
    /// - Returns: The resulting tool window configuration.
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

    /// A tool window owned by a specific window, such as a document inspector.
    ///
    /// Behaves like ``tool``, except it closes automatically via ``Window/close()`` before `owner` closes (without
    /// consulting ``Window/shouldClose()``). Attach `owner` before attaching this window; otherwise it is a programming
    /// error.
    ///
    /// On macOS, this uses the same panel style as ``tool`` (or ``tool(hud:)`` when `hud` is `true`). On Windows, it
    /// stays above `owner` and hides while `owner` is minimised. On Linux, `owner` becomes its transient parent.
    ///
    /// ```swift
    /// let inspector = InspectorWindow(configuration: .tool(owner: documentWindow).closable(false))
    /// let controls = ControlsWindow(configuration: .tool(owner: playerWindow, hud: true))
    /// ```
    ///
    /// - Parameters:
    ///   - owner: The owning window, held weakly.
    ///   - hud: Whether to style the window as a HUD panel on macOS. Defaults to `false`.
    /// - Returns: The resulting tool window configuration.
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

    /// Returns a copy with the minimum content area size set.
    ///
    /// Smaller ``Window/size`` values are clamped to this minimum. Where minimum and maximum conflict, the minimum
    /// takes precedence.
    ///
    /// Sets ``AppKitWindowConfiguration/contentMinSize`` on macOS, ``Win32WindowConfiguration/minimumClientSize`` on
    /// Windows, and ``GTK4WindowConfiguration/minimumContentSize`` on Linux.
    ///
    /// - Parameter size: The minimum content area size, or `nil` for no minimum.
    /// - Returns: The updated configuration.
    public func minimumSize(_ size: Size?) -> WindowConfiguration {
        appKit { $0.contentMinSize = size }.win32 { $0.minimumClientSize = size }.gtk { $0.minimumContentSize = size }
    }

    /// Returns a copy with the maximum content area size set.
    ///
    /// Larger ``Window/size`` values and fit-to-content sizing are clamped to this maximum.
    ///
    /// Sets ``AppKitWindowConfiguration/contentMaxSize`` on macOS, ``Win32WindowConfiguration/maximumClientSize`` on
    /// Windows, and ``GTK4WindowConfiguration/maximumContentSize`` on Linux (where GTK 4 does not restrict user
    /// resizing).
    ///
    /// - Parameter size: The maximum content area size, or `nil` for no maximum.
    /// - Returns: The updated configuration.
    public func maximumSize(_ size: Size?) -> WindowConfiguration {
        appKit { $0.contentMaxSize = size }.win32 { $0.maximumClientSize = size }.gtk { $0.maximumContentSize = size }
    }

    /// Returns a copy setting whether the user can resize the window.
    ///
    /// Programmatic updates to ``Window/size`` are always allowed.
    ///
    /// Toggles ``AppKitWindowConfiguration/StyleMask/resizable`` on macOS,
    /// ``Win32WindowConfiguration/Style/thickFrame`` on Windows, and sets ``GTK4WindowConfiguration/isResizable`` on
    /// Linux.
    ///
    /// - Parameter isResizable: Whether the user can resize the window.
    /// - Returns: The updated configuration.
    public func resizable(_ isResizable: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.resizable, isResizable) }
            .win32 { $0.style.set(.thickFrame, isResizable) }
            .gtk { $0.isResizable = isResizable }
    }

    /// Returns a copy setting whether the window has a minimise button.
    ///
    /// Toggles ``AppKitWindowConfiguration/StyleMask/miniaturizable`` on macOS and
    /// ``Win32WindowConfiguration/Style/minimizeBox`` on Windows. Has no effect on Linux because GTK 4 does not allow
    /// omitting the minimise button.
    ///
    /// - Parameter isMinimizable: Whether the user can minimise the window.
    /// - Returns: The updated configuration.
    public func minimizable(_ isMinimizable: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.miniaturizable, isMinimizable) }.win32 { $0.style.set(.minimizeBox, isMinimizable) }
    }

    /// Returns a copy setting whether the window has a close button.
    ///
    /// When `false`, the user cannot close the window interactively, though code can still call ``Window/close()``.
    ///
    /// Toggles ``AppKitWindowConfiguration/StyleMask/closable`` on macOS (also disabling ⌘W), and sets
    /// ``Win32WindowConfiguration/isCloseEnabled`` on Windows and ``GTK4WindowConfiguration/isDeletable`` on Linux.
    ///
    /// - Parameter isClosable: Whether the user can close the window.
    /// - Returns: The updated configuration.
    public func closable(_ isClosable: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.closable, isClosable) }
            .win32 { $0.isCloseEnabled = isClosable }
            .gtk { $0.isDeletable = isClosable }
    }

    /// Returns a copy setting whether the window floats above ordinary windows.
    ///
    /// Sets ``AppKitWindowConfiguration/level`` to ``AppKitWindowConfiguration/Level/floating`` or
    /// ``AppKitWindowConfiguration/Level/normal`` on macOS, and toggles
    /// ``Win32WindowConfiguration/ExtendedStyle/topmost`` on Windows. Has no effect on Linux (GTK 4 does not support
    /// floating windows; ``tool`` windows stay above the active window instead).
    ///
    /// - Parameter isFloating: Whether the window floats above ordinary windows.
    /// - Returns: The updated configuration.
    public func floating(_ isFloating: Bool) -> WindowConfiguration {
        appKit { $0.level = isFloating ? .floating : .normal }.win32 { $0.extendedStyle.set(.topmost, isFloating) }
    }

    /// Returns a copy setting whether the window and its page have transparent backgrounds.
    ///
    /// In a transparent window, whatever is behind it shows through wherever the page's CSS does not paint; `html` and
    /// `body` must have transparent backgrounds. Often combined with ``frameless(_:)``:
    ///
    /// ```swift
    /// configuration: .normal.frameless(true).transparent(true)
    /// ```
    ///
    /// Removes any colour set by ``backgroundColor(_:)`` and any material set by ``systemBackdrop(_:)``, whether
    /// `isTransparent` is `true` or `false`.
    ///
    /// Updates ``AppKitWindowConfiguration/webViewDrawsBackground``, ``AppKitWindowConfiguration/isOpaque``, and
    /// ``AppKitWindowConfiguration/backgroundColor`` on macOS; ``Win32WindowConfiguration/webViewDrawsBackground``,
    /// ``Win32WindowConfiguration/isOpaque``, ``Win32WindowConfiguration/backgroundColor`` and
    /// ``Win32WindowConfiguration/systemBackdrop`` on Windows; and ``GTK4WindowConfiguration/webViewDrawsBackground``,
    /// ``GTK4WindowConfiguration/isOpaque`` and ``GTK4WindowConfiguration/backgroundColor`` on Linux.
    ///
    /// - Important: On macOS, page transparency requires the `ApplePrivateAPIs` package trait because WebKit provides
    /// no public API for it. Note that Apple may reject App Store builds using private APIs. Without the trait, the
    /// page remains opaque and a warning is logged in debug builds:
    ///
    ///   ```swift
    ///   .package(
    ///       url: "https://github.com/SwiftDuet/SwiftDuet.git", from: "1.8.0", traits: [.defaults, "ApplePrivateAPIs"]
    ///   )
    ///   ```
    ///
    /// - Parameter isTransparent: Whether the window and its page are transparent.
    /// - Returns: The updated configuration.
    public func transparent(_ isTransparent: Bool) -> WindowConfiguration {
        appKit {
            $0.webViewDrawsBackground = !isTransparent
            $0.isOpaque = !isTransparent
            $0.backgroundColor = isTransparent ? .clear : .standard
        }.win32 {
            $0.webViewDrawsBackground = !isTransparent
            $0.isOpaque = !isTransparent
            $0.backgroundColor = nil
            $0.systemBackdrop = nil
        }.gtk {
            $0.webViewDrawsBackground = !isTransparent
            $0.isOpaque = !isTransparent
            $0.backgroundColor = nil
        }
    }

    /// Returns a copy setting the colour shown until the page paints, instead of the webview's white.
    ///
    /// Avoids the white flash while a window opens: pick the background colour of the page's `body`, so the window
    /// looks the same before and after the page paints. The alpha channel is ignored.
    ///
    /// ```swift
    /// configuration: .normal.backgroundColor("#1E1E1E")
    /// ```
    ///
    /// Sets ``AppKitWindowConfiguration/backgroundColor`` to ``AppKitWindowConfiguration/BackgroundColor/color(_:)`` on
    /// macOS, where the webview stays invisible until WebKit has drawn its first page in the shown window, showing the
    /// window's background instead (without a colour, AppKit's default background shows there); and
    /// ``Win32WindowConfiguration/backgroundColor`` on Windows and ``GTK4WindowConfiguration/backgroundColor`` on
    /// Linux, where the colour paints both the window and the webview, so it also shows wherever a loaded page's CSS
    /// does not paint. Has no effect on a ``transparent(_:)`` window, and ``transparent(_:)`` replaces it.
    ///
    /// - Parameter color: The colour, or `nil` for each system's default.
    /// - Returns: The updated configuration.
    public func backgroundColor(_ color: Color?) -> WindowConfiguration {
        appKit { $0.backgroundColor = color.map { .color($0) } ?? .standard }
            .win32 { $0.backgroundColor = color }
            .gtk { $0.backgroundColor = color }
    }

    /// Returns a copy setting the material that Windows draws behind the page, such as Mica or Acrylic.
    ///
    /// The material shows wherever the page's CSS does not paint; `html` and `body` must have transparent backgrounds:
    ///
    /// ```swift
    /// configuration: .normal.systemBackdrop(.mica)
    /// ```
    ///
    /// Sets both ``Win32WindowConfiguration/systemBackdrop`` and ``Win32WindowConfiguration/webViewDrawsBackground`` on
    /// Windows, where it requires Windows 11 version 22H2; on earlier versions the window looks as it would without the
    /// material, in the colour set by ``backgroundColor(_:)`` if there is one. ``transparent(_:)`` replaces it.
    ///
    /// Has no effect on macOS, whose materials are set with ``AppKitWindowConfiguration/visualEffect``, nor on Linux,
    /// which has none. There, a page without a background of its own shows the webview's.
    ///
    /// - Parameter backdrop: The material, or `nil` for none, which gives the page its background back.
    /// - Returns: The updated configuration.
    public func systemBackdrop(_ backdrop: Win32WindowConfiguration.SystemBackdrop?) -> WindowConfiguration {
        win32 {
            $0.systemBackdrop = backdrop
            $0.webViewDrawsBackground = backdrop == nil
        }
    }

    /// Returns a copy setting whether the page can be inspected with the web engine's developer tools.
    ///
    /// The developer tools show the page's console, its elements and styles, its scripts and its network requests. A
    /// page is inspectable in debug builds and not in release builds, unless this modifier says otherwise, such as to
    /// inspect a release build:
    ///
    /// ```swift
    /// configuration: .normal.inspectable(true)
    /// ```
    ///
    /// Sets ``AppKitWindowConfiguration/webViewIsInspectable`` on macOS, where Web Inspector opens on the page from
    /// Safari's Develop menu (on macOS 13.3 or later); ``Win32WindowConfiguration/webViewIsInspectable`` on Windows,
    /// where F12, Ctrl+Shift+I or Inspect in the page's context menu opens the developer tools; and
    /// ``GTK4WindowConfiguration/webViewIsInspectable`` on Linux, where Inspect Element in the page's context menu
    /// opens Web Inspector.
    ///
    /// - Parameter isInspectable: Whether the page can be inspected.
    /// - Returns: The updated configuration.
    public func inspectable(_ isInspectable: Bool) -> WindowConfiguration {
        appKit { $0.webViewIsInspectable = isInspectable }
            .win32 { $0.webViewIsInspectable = isInspectable }
            .gtk { $0.webViewIsInspectable = isInspectable }
    }

    /// Returns a copy setting whether files and non-file images dropped on the page reach the window.
    ///
    /// Mark drop zones in HTML with `data-be-drop`, whose value names the zone. While a drag carrying files or an image
    /// hovers over the window, the zone under the pointer receives the `data-be-drop-active` attribute for CSS
    /// highlighting. Dropping files on a zone calls ``Window/didDropFiles(_:on:)`` with their URLs and the zone name;
    /// dropping a non-file image (such as one dragged from a browser) calls ``Window/didDropImage(_:type:on:)``.
    /// Anything dropped outside a zone is ignored, and file paths never reach the page:
    ///
    /// ```html
    /// <section data-be-drop="attachments">Drop the attachments here</section>
    /// <style>[data-be-drop-active] { outline: 2px dashed; }</style>
    /// ```
    ///
    /// ```swift
    /// configuration: .normal.acceptsFileDrops(true)
    /// ```
    ///
    /// Drags carrying neither files nor an image (such as text), as well as drags originating inside the application
    /// (such as dragging one of the page's own images), stay with the page. On macOS and Linux, SwiftDuet intercepts
    /// external file and image drags before the web engine, so the page does not receive HTML5 drag events for them;
    /// on Windows, HTML5 drag events remain active.
    ///
    /// Sets ``AppKitWindowConfiguration/webViewAcceptsFileDrops`` on macOS,
    /// ``Win32WindowConfiguration/webViewAcceptsFileDrops`` on Windows and
    /// ``GTK4WindowConfiguration/webViewAcceptsFileDrops`` on Linux.
    ///
    /// - Parameter acceptsFileDrops: Whether files and non-file images dropped on the page reach the window. Defaults
    ///   to `false`.
    /// - Returns: The updated configuration.
    public func acceptsFileDrops(_ acceptsFileDrops: Bool) -> WindowConfiguration {
        appKit { $0.webViewAcceptsFileDrops = acceptsFileDrops }
            .win32 { $0.webViewAcceptsFileDrops = acceptsFileDrops }
            .gtk { $0.webViewAcceptsFileDrops = acceptsFileDrops }
    }

    /// Returns a copy setting whether the window omits its frame and title bar.
    ///
    /// A frameless window shows only the page. Users move it by dragging elements marked with `data-be-drag`, and
    /// double-clicking those regions does what double-clicking a title bar does: on macOS, it zooms the window, if the
    /// user can resize it; on Windows and Linux, what the system does with a title bar's double click:
    ///
    /// ```html
    /// <header data-be-drag>
    ///   <h1>Notes</h1>
    ///   <button>Close</button>   <!-- buttons, links and fields never drag the window -->
    /// </header>
    /// ```
    ///
    /// Toggles ``AppKitWindowConfiguration/StyleMask/titled`` on macOS, ``Win32WindowConfiguration/Style/caption`` on
    /// Windows, and ``GTK4WindowConfiguration/isDecorated`` on Linux.
    ///
    /// - Parameter isFrameless: Whether the window has no frame.
    /// - Returns: The updated configuration.
    public func frameless(_ isFrameless: Bool) -> WindowConfiguration {
        appKit { $0.styleMask.set(.titled, !isFrameless) }
            .win32 { $0.style.set(.caption, !isFrameless) }
            .gtk { $0.isDecorated = !isFrameless }
    }

    /// Returns a copy setting the window's icon from raw PNG data.
    ///
    /// Supplying in-memory PNG data lets each window use its own icon (for instance, a distinct document or tool icon)
    /// without needing a file on disk. Providing a square image of at least 256 × 256 pixels covers all display scales.
    ///
    /// ```swift
    /// let png = try Data(contentsOf: Bundle.module.url(forResource: "Inspector", withExtension: "png")!)
    /// configuration: .tool(owner: owner).icon(png: png)
    /// ```
    ///
    /// Sets ``Win32WindowConfiguration/pngIcon`` on Windows (overriding ``Win32WindowConfiguration/icon``) and
    /// ``GTK4WindowConfiguration/pngIcon`` on Linux. Has no effect on macOS, which always uses the application icon.
    /// Invalid PNG data is logged on attach and falls back to the system default.
    ///
    /// - Parameter png: Raw PNG image data.
    /// - Returns: The updated configuration.
    public func icon(png: Data) -> WindowConfiguration {
        win32 { $0.pngIcon = png }.gtk { $0.pngIcon = png }
    }

    /// Returns a copy setting the window's icon from a PNG file URL.
    ///
    /// Reads the file immediately so later changes to the file do not affect the configuration. Logs a warning and
    /// returns `self` unchanged if the file cannot be read.
    ///
    /// ```swift
    /// let png = Bundle.module.url(forResource: "Inspector", withExtension: "png")!
    /// configuration: .tool(owner: owner).icon(png: png)
    /// ```
    ///
    /// - Parameter png: The URL of a PNG file.
    /// - Returns: The updated configuration.
    public func icon(png: URL) -> WindowConfiguration {
        do {
            return try icon(png: Data(contentsOf: png))
        }
        catch {
            SDLogger.swiftDuet.warning("The icon in \(png.decodedPath) can't be read: \(error)")
            return self
        }
    }

    /// Returns a copy with macOS settings modified by `change`.
    ///
    /// ```swift
    /// let configuration = WindowConfiguration.normal.appKit { $0.hidesOnDeactivate = true }
    /// ```
    ///
    /// - Parameter change: Closure that modifies the macOS settings.
    /// - Returns: The updated configuration.
    public func appKit(_ change: (inout AppKitWindowConfiguration) -> Void) -> WindowConfiguration {
        var configuration = self
        change(&configuration.appKit)
        return configuration
    }

    /// Returns a copy with Windows settings modified by `change`.
    ///
    /// - Parameter change: Closure that modifies the Windows settings.
    /// - Returns: The updated configuration.
    public func win32(_ change: (inout Win32WindowConfiguration) -> Void) -> WindowConfiguration {
        var configuration = self
        change(&configuration.win32)
        return configuration
    }

    /// Returns a copy with Linux settings modified by `change`.
    ///
    /// - Parameter change: Closure that modifies the Linux settings.
    /// - Returns: The updated configuration.
    public func gtk(_ change: (inout GTK4WindowConfiguration) -> Void) -> WindowConfiguration {
        var configuration = self
        change(&configuration.gtk)
        return configuration
    }
}
