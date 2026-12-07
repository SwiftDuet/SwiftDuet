// MARK: - WindowConfiguration + AppKit

/// What the platform-neutral core reads from a configuration, taken from the settings of macOS.
///
/// Each port provides these properties, so the core never needs to know which platform's settings apply.
extension WindowConfiguration {
    /// The smallest size of the content area on this platform, or `nil` for no minimum.
    var platformMinimumSize: Size? {
        appKit.contentMinSize
    }

    /// The largest size of the content area on this platform, or `nil` for no maximum.
    var platformMaximumSize: Size? {
        appKit.contentMaxSize
    }

    /// The window that owns this one on this platform, or `nil` for none.
    var platformOwner: Window? {
        appKit.owner
    }

    /// Whether the window is a tool window on this platform, which doesn't keep the application running: a panel.
    var platformIsToolWindow: Bool {
        appKit.kind == .panel
    }
}
