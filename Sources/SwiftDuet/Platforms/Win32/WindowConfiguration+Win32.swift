// MARK: - WindowConfiguration + Win32

/// Platform-neutral accessors bridging Windows-specific configuration settings into the core layer.
extension WindowConfiguration {
    /// Minimum allowed content-area size on Windows, or `nil` if unconstrained.
    var platformMinimumSize: Size? {
        win32.minimumClientSize
    }

    /// Maximum allowed content-area size on Windows, or `nil` if unconstrained.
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
