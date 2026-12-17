import Foundation

// MARK: - AppKitStatusItemIcon

/// The icon of a status item in macOS's menu bar, named after AppKit's images.
///
/// The menu bar's icons are usually 16 to 18 points high. A template image, the usual kind, is drawn only by its
/// opacity: macOS paints it to suit the menu bar, light or dark, and highlights it while its menu is open. Each of SF
/// Symbols' symbols is one. ``StatusItemIcon``'s presets and modifiers change these settings for you; change them
/// directly for what only macOS can do.
public struct AppKitStatusItemIcon: Sendable, Hashable {
    /// Where an image comes from.
    public enum Image: Sendable, Hashable {
        /// A symbol of SF Symbols, by name, such as `"cloud"`.
        case sfSymbol(String)
        /// The bytes of a PNG image, drawn at ``AppKitStatusItemIcon/scale``.
        case png(Data)
    }

    /// The image shown on a menu bar of either appearance, unless the appearance's own is given, or `nil` for none. The
    /// default is `nil`.
    public var image: Image?

    /// The image shown on a light menu bar, or `nil` to show ``image`` there. The default is `nil`.
    ///
    /// The menu bar's appearance follows the system's, and the wallpaper behind it.
    public var lightImage: Image?

    /// The image shown on a dark menu bar, or `nil` to show ``image`` there. The default is `nil`.
    public var darkImage: Image?

    /// How many of a PNG image's pixels make a point. The default is 2, for screens of high resolution: an image 36
    /// pixels high is an icon of 18 points.
    ///
    /// A scale that isn't a finite number greater than 0 is a programming error, reported when the icon is shown; in
    /// release builds, the item takes no room in the menu bar.
    public var scale: Double = 2

    /// A Boolean value that indicates whether macOS paints the image to suit the menu bar, using only its opacity. The
    /// default is `true`.
    public var isTemplate = true

    /// Creates the settings of an icon without an image.
    public init() {
    }
}
