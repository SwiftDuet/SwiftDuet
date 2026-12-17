import Foundation

// MARK: - Win32StatusItemIcon

/// Windows taskbar notification area configuration for a ``StatusItem`` icon.
///
/// Because Windows does not auto-tint notification area icons, supply separate light/dark variants if needed; SwiftDuet
/// switches automatically when the taskbar theme changes and rescales across DPI levels (typically 16–32 px).
/// ``StatusItemIcon`` presets and modifiers populate these properties automatically; customise them directly for `.ico`
/// assets.
public struct Win32StatusItemIcon: Sendable, Hashable {
    /// Icon image source.
    public enum Image: Sendable, Hashable {
        /// Multi-resolution `.ico` file URL (loaded each time an icon size is needed so Windows selects the best
        /// frame).
        case ico(URL)
        /// PNG bytes scaled proportionally and letterboxed cleanly into a square icon if non-square.
        case png(Data)
    }

    /// Default icon image used when no theme-specific variant applies, or `nil` for none (default `nil`).
    public var image: Image?

    /// Icon image used on light taskbars, or `nil` to fall back to ``image`` (default `nil`).
    public var lightImage: Image?

    /// Icon image used on dark taskbars, or `nil` to fall back to ``image`` (default `nil`).
    public var darkImage: Image?

    /// Creates an empty Windows status icon configuration.
    public init() {
    }
}
