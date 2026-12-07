// MARK: - WindowConfiguration + GTK

/// What the platform-neutral core reads from a configuration, taken from the settings of GTK 4.
extension WindowConfiguration {
    /// The smallest size of the content area on this platform, or `nil` for no minimum.
    var platformMinimumSize: Size? {
        gtk.minimumContentSize
    }

    /// The largest size of the content area on this platform, or `nil` for no maximum.
    var platformMaximumSize: Size? {
        gtk.maximumContentSize
    }

    /// The window that owns this one on this platform, or `nil` for none: its transient parent.
    var platformOwner: Window? {
        gtk.transientFor
    }

    /// Whether the window is a tool window on this platform, which doesn't keep the application running: one that is
    /// transient for another window, or for the window activated last.
    var platformIsToolWindow: Bool {
        gtk.transientFor != nil || gtk.isTransientForActiveWindow
    }
}
