import Foundation

// MARK: - Win32StatusItemIcon

/// The icon of a status item in the notification area of Windows's taskbar, named after Win32's icons.
///
/// Windows doesn't paint these icons to suit the taskbar, which is dark by default and light when the user chooses it,
/// so an icon can have an image for each, and the item changes its image when the user changes the taskbar's. The image
/// is drawn in the size of the notification area's icons on the screen, from 16 pixels at 100 % to 32 at 200 %, and
/// again when that size changes. ``StatusItemIcon``'s presets and modifiers change these settings for you; change them
/// directly for what only Windows can do.
public struct Win32StatusItemIcon: Sendable, Hashable {
    /// Where an image comes from.
    public enum Image: Sendable, Hashable {
        /// An `.ico` file, which holds an image for each size, of which the system takes the closest. The file is read
        /// each time the image is drawn.
        case ico(URL)
        /// The bytes of a PNG image, scaled to the size, with its proportions. One that isn't square is made to fit,
        /// centred, with a transparent margin.
        case png(Data)
    }

    /// The image shown on a taskbar of either colour, unless the colour's own is given, or `nil` for none. The default
    /// is `nil`.
    public var image: Image?

    /// The image shown on a light taskbar, or `nil` to show ``image`` there. The default is `nil`.
    public var lightImage: Image?

    /// The image shown on a dark taskbar, or `nil` to show ``image`` there. The default is `nil`.
    public var darkImage: Image?

    /// Creates the settings of an icon without an image.
    public init() {
    }
}
