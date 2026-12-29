import WindowsLayer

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

    /// Whether files dropped on the page reach ``Window/didDropFiles(_:on:)`` on Windows.
    var platformAcceptsFileDrops: Bool {
        win32.webViewAcceptsFileDrops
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

extension Win32WindowConfiguration.SystemBackdrop {
    /// The layer's corresponding material.
    var native: WLBackdrop {
        switch self {
        case .mica:
            .mainWindow
        case .micaAlt:
            .tabbedWindow
        case .acrylic:
            .transientWindow
        }
    }
}
