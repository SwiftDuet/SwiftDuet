// MARK: - WindowConfiguration + Win32

/// What the platform-neutral core reads from a configuration, taken from the settings of Windows.
extension WindowConfiguration {
    /// The smallest size of the content area on this platform, or `nil` for no minimum.
    var platformMinimumSize: Size? {
        win32.minimumClientSize
    }

    /// The largest size of the content area on this platform, or `nil` for no maximum.
    var platformMaximumSize: Size? {
        win32.maximumClientSize
    }

    /// The window that owns this one on this platform, or `nil` for none.
    var platformOwner: Window? {
        win32.owner
    }

    /// Whether the window is a tool window on this platform, which doesn't keep the application running: one with the
    /// extended style of a tool window.
    var platformIsToolWindow: Bool {
        win32.extendedStyle.contains(.toolWindow)
    }
}
