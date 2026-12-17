import Foundation

// MARK: - GTK4StatusItemIcon

/// Linux desktop panel configuration for a ``StatusItem`` icon (freedesktop icon theme name, PNG fallback, or both).
///
/// The desktop panel looks up ``themeName`` in the active icon theme (`-symbolic` names follow panel foreground
/// colours) and falls back to ``png`` when absent or uninstalled. ``StatusItemIcon`` presets and modifiers populate
/// these properties automatically; customise them directly for Linux-specific icon names.
///
/// Panels typically scale PNG icons to 16–24 px (or larger on HiDPI displays); 32×32 or 64×64 works well across
/// environments.
public struct GTK4StatusItemIcon: Sendable, Hashable {
    /// Icon name in the user's icon theme (such as `"mail-unread-symbolic"`), or `nil` for none (default `nil`).
    public var themeName: String?

    /// Fallback PNG bytes shown when ``themeName`` is `nil` or missing from the icon theme (default `nil`).
    public var png: Data?

    /// Creates an empty Linux status icon configuration.
    public init() {
    }
}
