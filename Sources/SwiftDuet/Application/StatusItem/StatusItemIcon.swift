import Foundation

// MARK: - StatusItemIcon

/// Cross-platform icon specification for a ``StatusItem``.
///
/// Each platform handles status icons differently (macOS uses tinted template images or SF Symbols, Windows switches
/// between light and dark taskbar variants, and Linux uses theme icon names with PNG fallbacks). This struct stores
/// per-platform settings (``appKit``, ``win32``, and ``gtk``) so a single definition compiles and renders cleanly
/// everywhere.
///
/// Start from ``png(_:light:dark:)-(Data,_,_)`` and layer platform overrides with modifiers (when multiple modifiers
/// target the same platform, the last call wins):
///
/// ```swift
/// override var icon: StatusItemIcon {
///     .png(isSyncing ? syncingPNG : idlePNG, light: isSyncing ? syncingForLightPNG : idleForLightPNG)
///         .appleSFSymbol(isSyncing ? "arrow.triangle.2.circlepath" : "checkmark.circle")
/// }
/// ```
///
/// Use platform closures for OS-specific formats such as Windows `.ico` files:
///
/// ```swift
/// let ico = Bundle.module.url(forResource: "Sync", withExtension: "ico")!
/// let icon = StatusItemIcon.png(png).win32 { $0.image = .ico(ico) }
/// ```
///
/// An icon with no image for the current platform logs a programming error and takes up no space in release builds
/// until populated.
public struct StatusItemIcon: Sendable, Hashable {
    /// macOS-specific icon settings.
    public var appKit: AppKitStatusItemIcon

    /// Windows-specific icon settings.
    public var win32: Win32StatusItemIcon

    /// Linux/GTK-specific icon settings.
    public var gtk: GTK4StatusItemIcon

    /// Creates an icon with explicit per-platform settings (all empty by default).
    ///
    /// - Parameters:
    ///   - appKit: macOS settings.
    ///   - win32: Windows settings.
    ///   - gtk: Linux/GTK settings.
    public init(
        appKit: AppKitStatusItemIcon = AppKitStatusItemIcon(),
        win32: Win32StatusItemIcon = Win32StatusItemIcon(),
        gtk: GTK4StatusItemIcon = GTK4StatusItemIcon()
    ) {
        self.appKit = appKit
        self.win32 = win32
        self.gtk = gtk
    }

    // MARK: Presets

    /// Creates an icon from in-memory PNG data, with optional light and dark appearance variants.
    ///
    /// Shorthand for `StatusItemIcon().png(_:light:dark:)`.
    ///
    /// - Parameters:
    ///   - any: Default PNG data used when no light/dark variant applies.
    ///   - light: Optional PNG data for light backgrounds.
    ///   - dark: Optional PNG data for dark backgrounds.
    /// - Returns: Configured icon.
    public static func png(_ any: Data, light: Data? = nil, dark: Data? = nil) -> StatusItemIcon {
        StatusItemIcon().png(any, light: light, dark: dark)
    }

    /// Creates an icon from PNG file URLs, with optional light and dark appearance variants (returns an empty icon if a
    /// file cannot be read).
    ///
    /// Shorthand for `StatusItemIcon().png(_:light:dark:)`.
    ///
    /// - Parameters:
    ///   - any: Default PNG file URL.
    ///   - light: Optional PNG file URL for light backgrounds.
    ///   - dark: Optional PNG file URL for dark backgrounds.
    /// - Returns: Configured icon.
    public static func png(_ any: URL, light: URL? = nil, dark: URL? = nil) -> StatusItemIcon {
        StatusItemIcon().png(any, light: light, dark: dark)
    }

    /// Creates an icon displaying an SF Symbol on Apple platforms (and empty elsewhere until chained with another
    /// modifier such as ``png(_:light:dark:)-(Data,_,_)``).
    ///
    /// - Parameter name: SF Symbol name (such as `"cloud"`).
    /// - Returns: Configured icon.
    public static func appleSFSymbol(_ name: String) -> StatusItemIcon {
        StatusItemIcon().appleSFSymbol(name)
    }

    // MARK: Modifiers

    /// Returns a copy configured with PNG image bytes on all platforms, selecting light/dark variants where supported.
    ///
    /// - **macOS**: When only `any` is given, configures a template image (`36px` tall for an `18pt` Retina icon)
    /// tinted automatically by macOS. Supplying `light` or `dark` disables template mode and switches dynamically by
    /// menu bar appearance.
    /// - **Windows**: Scales to the system notification-area icon size (16–32 px; 32×32 or 64×64 works across DPIs) and
    /// tracks light/dark taskbar theme changes.
    /// - **Linux**: Displays `any` as fallback when ``GTK4StatusItemIcon/themeName`` is absent from the icon theme.
    ///
    /// ```swift
    /// .png(cloudPNG, light: cloudForLightPNG)
    /// ```
    ///
    /// Invalid PNG data logs a warning when displayed.
    ///
    /// - Parameters:
    ///   - any: Default PNG data used when no light/dark variant applies.
    ///   - light: Optional PNG data for light backgrounds.
    ///   - dark: Optional PNG data for dark backgrounds.
    /// - Returns: Updated icon copy.
    public func png(_ any: Data, light: Data? = nil, dark: Data? = nil) -> StatusItemIcon {
        appKit { settings in
            settings.image = .png(any)
            settings.lightImage = light.map { .png($0) }
            settings.darkImage = dark.map { .png($0) }
            settings.isTemplate = light == nil && dark == nil
        }.win32 { settings in
            settings.image = .png(any)
            settings.lightImage = light.map { .png($0) }
            settings.darkImage = dark.map { .png($0) }
        }.gtk { $0.png = any }
    }

    /// Reads PNG files synchronously and delegates to ``png(_:light:dark:)-(Data,_,_)`` (logging a warning and leaving
    /// the icon unchanged if a file cannot be read).
    ///
    /// ```swift
    /// .png(Bundle.module.url(forResource: "Cloud", withExtension: "png")!)
    /// ```
    ///
    /// - Parameters:
    ///   - any: Default PNG file URL.
    ///   - light: Optional PNG file URL for light backgrounds.
    ///   - dark: Optional PNG file URL for dark backgrounds.
    /// - Returns: Updated icon copy.
    public func png(_ any: URL, light: URL? = nil, dark: URL? = nil) -> StatusItemIcon {
        guard let anyPNG = Self.read(any) else {
            return self
        }
        var lightPNG: Data?
        if let light {
            guard let png = Self.read(light) else {
                return self
            }
            lightPNG = png
        }
        var darkPNG: Data?
        if let dark {
            guard let png = Self.read(dark) else {
                return self
            }
            darkPNG = png
        }
        return png(anyPNG, light: lightPNG, dark: darkPNG)
    }

    /// Returns a copy using an SF Symbol template image on macOS while keeping other platforms unchanged.
    ///
    /// ```swift
    /// .png(cloudPNG).appleSFSymbol("cloud")   // SF Symbol on macOS, PNG elsewhere
    /// ```
    ///
    /// Clears ``AppKitStatusItemIcon/lightImage`` and ``AppKitStatusItemIcon/darkImage`` and enables
    /// ``AppKitStatusItemIcon/isTemplate``. Unknown symbol names log a programming error when displayed.
    ///
    /// - Parameter name: SF Symbol name (such as `"cloud"`).
    /// - Returns: Updated icon copy.
    public func appleSFSymbol(_ name: String) -> StatusItemIcon {
        appKit { settings in
            settings.image = .sfSymbol(name)
            settings.lightImage = nil
            settings.darkImage = nil
            settings.isTemplate = true
        }
    }

    /// Returns a copy with macOS-specific settings modified by `change`.
    ///
    /// ```swift
    /// let icon = StatusItemIcon.png(png).appKit { $0.isTemplate = false }
    /// ```
    ///
    /// - Parameter change: Closure mutating the macOS configuration.
    /// - Returns: Updated icon copy.
    public func appKit(_ change: (inout AppKitStatusItemIcon) -> Void) -> StatusItemIcon {
        var icon = self
        change(&icon.appKit)
        return icon
    }

    /// Returns a copy with Windows-specific settings modified by `change`.
    ///
    /// - Parameter change: Closure mutating the Windows configuration.
    /// - Returns: Updated icon copy.
    public func win32(_ change: (inout Win32StatusItemIcon) -> Void) -> StatusItemIcon {
        var icon = self
        change(&icon.win32)
        return icon
    }

    /// Returns a copy with Linux/GTK-specific settings modified by `change`.
    ///
    /// - Parameter change: Closure mutating the Linux/GTK configuration.
    /// - Returns: Updated icon copy.
    public func gtk(_ change: (inout GTK4StatusItemIcon) -> Void) -> StatusItemIcon {
        var icon = self
        change(&icon.gtk)
        return icon
    }

    /// Reads PNG bytes from `url`, logging a warning and returning `nil` on failure.
    private static func read(_ url: URL) -> Data? {
        do {
            return try Data(contentsOf: url)
        }
        catch {
            SDLogger.swiftDuet
                .warning("The status item icon in \(url.decodedPath) can't be read: \(error)")
            return nil
        }
    }
}
