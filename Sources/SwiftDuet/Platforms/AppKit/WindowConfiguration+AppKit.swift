// MARK: - WindowConfiguration + AppKit

/// Platform-specific ``WindowConfiguration`` values mapped from AppKit settings so the platform-neutral core stays
/// decoupled from platform types.
extension WindowConfiguration {
    /// Minimum content area size on macOS, or `nil` if unconstrained.
    var platformMinimumSize: Size? {
        appKit.contentMinSize
    }

    /// Maximum content area size on macOS, or `nil` if unconstrained.
    var platformMaximumSize: Size? {
        appKit.contentMaxSize
    }

    /// Whether files dropped on the page reach ``Window/didDropFiles(_:on:)`` on macOS.
    var platformAcceptsFileDrops: Bool {
        appKit.webViewAcceptsFileDrops
    }

    /// Owner window on macOS, or `nil` for none.
    var platformOwner: Window? {
        appKit.owner
    }

    /// Whether this window behaves as a tool window on macOS (an `NSPanel`, which does not keep the application
    /// running).
    var platformIsToolWindow: Bool {
        appKit.kind == .panel
    }
}
