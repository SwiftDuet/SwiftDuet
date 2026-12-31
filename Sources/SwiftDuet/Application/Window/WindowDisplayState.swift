/// Most recent window display state reported by the native window.
enum WindowDisplayState: Sendable {
    /// Normal unminimized, unmaximized window state.
    case normal
    /// Minimized to the Dock, taskbar, or desktop panel.
    case minimized
    /// Maximized or full screen (on macOS, also covering more than 90% of the visible screen area).
    case maximized
}
