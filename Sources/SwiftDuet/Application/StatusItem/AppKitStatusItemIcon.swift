import Foundation

// MARK: - AppKitStatusItemIcon

/// macOS configuration for a ``StatusItem`` menu bar icon.
///
/// Menu bar icons are typically 16–18 points tall. Template images (including SF Symbols) use opacity only so macOS can
/// automatically adapt colour to light/dark menu bars and open-menu highlights. ``StatusItemIcon`` presets and
/// modifiers configure these properties automatically; customise them directly for macOS-specific control.
public struct AppKitStatusItemIcon: Sendable, Hashable {
    /// Icon image source.
    public enum Image: Sendable, Hashable {
        /// SF Symbol name (such as `"cloud"`).
        case sfSymbol(String)
        /// PNG bytes rendered at ``AppKitStatusItemIcon/scale``.
        case png(Data)
    }

    /// Default icon image used when no light/dark variant applies, or `nil` for none (default `nil`).
    public var image: Image?

    /// Icon image used on light menu bars, or `nil` to fall back to ``image`` (default `nil`).
    public var lightImage: Image?

    /// Icon image used on dark menu bars, or `nil` to fall back to ``image`` (default `nil`).
    public var darkImage: Image?

    /// Pixel-to-point density for PNG icons (defaults to `2`, so a 36 px image renders at 18 pt).
    ///
    /// Non-positive values log a programming error and hide the item in release builds.
    public var scale: Double = 2

    /// Whether macOS treats the icon as a monochrome opacity template adapted to the menu bar appearance (defaults to
    /// `true`).
    public var isTemplate = true

    /// Creates an empty macOS status icon configuration.
    public init() {
    }
}
