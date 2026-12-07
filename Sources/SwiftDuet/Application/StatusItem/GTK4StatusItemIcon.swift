import Foundation

// MARK: - GTK4StatusItemIcon

/// The icon of a status item in the panel of a Linux desktop: a name in the icon theme, a PNG image, or both.
///
/// The panel looks the name up in the user's icon theme, where a name ending in `-symbolic` is drawn in the panel's
/// colours. The PNG image is shown when there's no name, or the theme doesn't have it, as for an application that
/// doesn't install its icons. ``StatusItemIcon``'s presets and modifiers change these settings for you; change them
/// directly for what only Linux can do.
///
/// The panel scales the PNG image to its icons' size, usually 16 to 24 pixels, or more on a screen with a larger scale;
/// an image of 32 × 32 or 64 × 64 pixels serves most panels.
public struct GTK4StatusItemIcon: Sendable, Hashable {
    /// The icon's name in the icon theme, such as `"mail-unread-symbolic"`, or `nil` for none. The default is `nil`.
    public var themeName: String?

    /// The bytes of a PNG image, shown when the theme has no icon of that name, or `nil` for none. The default is
    /// `nil`.
    public var png: Data?

    /// Creates the settings of an icon without an image.
    public init() {
    }
}
