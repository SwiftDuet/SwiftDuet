import Foundation

// MARK: - StatusItemIcon

/// The icon of a ``StatusItem``, described separately for each platform.
///
/// The platforms draw these icons differently: macOS paints a template image to suit the menu bar, and has SF Symbols;
/// Windows shows an image for the taskbar, which is dark by default and light when the user chooses it; Linux looks a
/// name up in the icon theme. So the icon holds one set of settings per platform, named after that platform's own API,
/// as ``WindowConfiguration`` does: ``appKit`` for macOS, ``win32`` for Windows and ``gtk`` for Linux. Only the
/// settings of the platform the application runs on are used, so one icon describes the item everywhere and compiles
/// everywhere.
///
/// You rarely fill in the settings one by one. Start from a PNG image, which every platform can show, and refine it
/// with modifiers. Each modifier returns a changed copy, and changes the settings of every platform that can do what it
/// asks; the others keep theirs. When two modifiers change the same platform's image, the one applied last wins:
///
/// ```swift
/// override var icon: StatusItemIcon {
///     .png(isSyncing ? syncingPNG : idlePNG, light: isSyncing ? syncingForLightPNG : idleForLightPNG)
///         .appleSFSymbol(isSyncing ? "arrow.triangle.2.circlepath" : "checkmark.circle")
/// }
/// ```
///
/// To change a setting that only one platform has, use the modifier named after that platform:
///
/// ```swift
/// let ico = Bundle.module.url(forResource: "Sync", withExtension: "ico")!
/// let icon = StatusItemIcon.png(png).win32 { $0.image = .ico(ico) }
/// ```
///
/// A status item without an image for the platform it runs on is a programming error; in release builds, it takes no
/// room in the menu bar, the notification area or the panel until it has one.
public struct StatusItemIcon: Sendable, Hashable {
    /// The settings used on macOS.
    public var appKit: AppKitStatusItemIcon

    /// The settings used on Windows.
    public var win32: Win32StatusItemIcon

    /// The settings used on Linux.
    public var gtk: GTK4StatusItemIcon

    /// Creates an icon from each platform's settings.
    ///
    /// Each platform's settings default to none, without an image.
    ///
    /// - Parameters:
    ///   - appKit: The settings used on macOS.
    ///   - win32: The settings used on Windows.
    ///   - gtk: The settings used on Linux.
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

    /// Returns an icon that is a PNG image on every platform, with other images for a light and a dark background.
    ///
    /// This is ``png(_:light:dark:)-(Data,_,_)`` applied to an icon without images.
    ///
    /// - Parameters:
    ///   - any: The bytes of the PNG image shown on any background, unless the background's own is given.
    ///   - light: The bytes of the PNG image shown on a light background, or `nil` to show `any` there.
    ///   - dark: The bytes of the PNG image shown on a dark background, or `nil` to show `any` there.
    /// - Returns: The icon.
    public static func png(_ any: Data, light: Data? = nil, dark: Data? = nil) -> StatusItemIcon {
        StatusItemIcon().png(any, light: light, dark: dark)
    }

    /// Returns an icon that is a PNG file's image on every platform, with other images for a light and a dark
    /// background.
    ///
    /// This is ``png(_:light:dark:)-(URL,_,_)`` applied to an icon without images.
    ///
    /// - Parameters:
    ///   - any: The URL of the PNG file shown on any background, unless the background's own is given.
    ///   - light: The URL of the PNG file shown on a light background, or `nil` to show `any` there.
    ///   - dark: The URL of the PNG file shown on a dark background, or `nil` to show `any` there.
    /// - Returns: The icon, without images if a file can't be read.
    public static func png(_ any: URL, light: URL? = nil, dark: URL? = nil) -> StatusItemIcon {
        StatusItemIcon().png(any, light: light, dark: dark)
    }

    /// Returns an icon that is a symbol of SF Symbols on Apple's platforms, and has no image on the others.
    ///
    /// This is ``appleSFSymbol(_:)-(String)`` applied to an icon without images; give the other platforms theirs with
    /// ``png(_:light:dark:)-(Data,_,_)``, applied before it.
    ///
    /// - Parameter name: The symbol's name, such as `"cloud"`, as the SF Symbols application shows it.
    /// - Returns: The icon.
    public static func appleSFSymbol(_ name: String) -> StatusItemIcon {
        StatusItemIcon().appleSFSymbol(name)
    }

    // MARK: Modifiers

    /// Returns a copy whose image is a PNG image on every platform, with other images for a light and a dark
    /// background.
    ///
    /// The image can come from memory, so it needs no file: it can be a resource compiled into the application, or one
    /// drawn when the state changes. Each platform shows the image for the background that its icon is drawn on, and
    /// `any` when that one isn't given:
    ///
    /// - On macOS, an image given only as `any` is a template, which macOS paints to suit the menu bar, using only its
    /// opacity, and highlights while its menu is open; draw it at twice its size in points, 36 pixels high for an icon
    /// of 18 points. With `light` or `dark`, the image isn't a template, and the one for the menu bar's appearance is
    /// drawn. This sets ``AppKitStatusItemIcon/image``, ``AppKitStatusItemIcon/lightImage``,
    ///   ``AppKitStatusItemIcon/darkImage`` and ``AppKitStatusItemIcon/isTemplate``, replacing a symbol.
    /// - On Windows, the image is drawn in the size of the notification area's icons on the screen, from 16 pixels to
    /// 32, so a square image of 32 × 32 pixels, or 64 × 64, serves every screen; the taskbar is dark by default, and
    /// light when the user chooses it, and the image changes when the user does. This sets
    ///   ``Win32StatusItemIcon/image``, ``Win32StatusItemIcon/lightImage`` and ``Win32StatusItemIcon/darkImage``.
    /// - On Linux, the panel doesn't say whether it's light or dark, so `any` is shown. This sets
    ///   ``GTK4StatusItemIcon/png``, which is shown when the icon theme has no ``GTK4StatusItemIcon/themeName``.
    ///
    /// ```swift
    /// .png(cloudPNG, light: cloudForLightPNG)
    /// ```
    ///
    /// Bytes that aren't a PNG image are reported when the icon is shown, and the item then takes no room, or keeps the
    /// image it had.
    ///
    /// - Parameters:
    ///   - any: The bytes of the PNG image shown on any background, unless the background's own is given.
    ///   - light: The bytes of the PNG image shown on a light background, or `nil` to show `any` there.
    ///   - dark: The bytes of the PNG image shown on a dark background, or `nil` to show `any` there.
    /// - Returns: The changed icon.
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

    /// Returns a copy whose image is a PNG file's image on every platform, with other images for a light and a dark
    /// background.
    ///
    /// This is a convenience for ``png(_:light:dark:)-(Data,_,_)``: it reads the files now, and the icon keeps their
    /// bytes. A file that can't be read is reported in the log, and the icon is returned as it was.
    ///
    /// ```swift
    /// .png(Bundle.module.url(forResource: "Cloud", withExtension: "png")!)
    /// ```
    ///
    /// - Parameters:
    ///   - any: The URL of the PNG file shown on any background, unless the background's own is given.
    ///   - light: The URL of the PNG file shown on a light background, or `nil` to show `any` there.
    ///   - dark: The URL of the PNG file shown on a dark background, or `nil` to show `any` there.
    /// - Returns: The changed icon.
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

    /// Returns a copy whose image on Apple's platforms is a symbol of SF Symbols.
    ///
    /// A symbol is a template, which macOS paints to suit the menu bar and highlights while the menu is open. It
    /// replaces the image that a modifier applied before gave macOS, such as a PNG image, and an image applied after it
    /// replaces it; the other platforms keep theirs:
    ///
    /// ```swift
    /// .png(cloudPNG).appleSFSymbol("cloud")   // the symbol on macOS, the PNG image elsewhere
    /// ```
    ///
    /// This sets ``AppKitStatusItemIcon/image`` to a symbol, removes ``AppKitStatusItemIcon/lightImage`` and
    /// ``AppKitStatusItemIcon/darkImage``, and sets ``AppKitStatusItemIcon/isTemplate``. A name that macOS doesn't know
    /// is a programming error, reported when the icon is shown; in release builds, the item takes no room in the menu
    /// bar.
    ///
    /// - Parameter name: The symbol's name, such as `"cloud"`, as the SF Symbols application shows it.
    /// - Returns: The changed icon.
    public func appleSFSymbol(_ name: String) -> StatusItemIcon {
        appKit { settings in
            settings.image = .sfSymbol(name)
            settings.lightImage = nil
            settings.darkImage = nil
            settings.isTemplate = true
        }
    }

    /// Returns a copy with the settings used on macOS changed by the given closure.
    ///
    /// Use this modifier for settings that only macOS has:
    ///
    /// ```swift
    /// let icon = StatusItemIcon.png(png).appKit { $0.isTemplate = false }
    /// ```
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed icon.
    public func appKit(_ change: (inout AppKitStatusItemIcon) -> Void) -> StatusItemIcon {
        var icon = self
        change(&icon.appKit)
        return icon
    }

    /// Returns a copy with the settings used on Windows changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed icon.
    public func win32(_ change: (inout Win32StatusItemIcon) -> Void) -> StatusItemIcon {
        var icon = self
        change(&icon.win32)
        return icon
    }

    /// Returns a copy with the settings used on Linux changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed icon.
    public func gtk(_ change: (inout GTK4StatusItemIcon) -> Void) -> StatusItemIcon {
        var icon = self
        change(&icon.gtk)
        return icon
    }

    /// The bytes of a file, or `nil`, with a warning in the log, if it can't be read.
    private static func read(_ url: URL) -> Data? {
        do {
            return try Data(contentsOf: url)
        }
        catch {
            SDLogger.swiftDuet
                .warning("The status item icon in \(url.path(percentEncoded: false)) can't be read: \(error)")
            return nil
        }
    }
}
