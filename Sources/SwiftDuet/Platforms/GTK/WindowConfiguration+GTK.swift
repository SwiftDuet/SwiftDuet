// MARK: - WindowConfiguration + GTK

/// Platform-specific ``WindowConfiguration`` values mapped from GTK 4 settings.
extension WindowConfiguration {
    /// Minimum content area size on Linux, or `nil` if unconstrained.
    var platformMinimumSize: Size? {
        gtk.minimumContentSize
    }

    /// Maximum content area size on Linux, or `nil` if unconstrained.
    var platformMaximumSize: Size? {
        gtk.maximumContentSize
    }

    /// Whether files dropped on the page reach ``Window/didDropFiles(_:on:)`` on Linux.
    var platformAcceptsFileDrops: Bool {
        gtk.webViewAcceptsFileDrops
    }

    /// Transient parent window owning this window on Linux, or `nil` for none.
    var platformOwner: Window? {
        gtk.transientFor
    }

    /// Whether this window behaves as a tool window on Linux (transient for an owner or the active window, so it does
    /// not keep the application running).
    var platformIsToolWindow: Bool {
        gtk.transientFor != nil || gtk.isTransientForActiveWindow
    }
}
