/// Most recent window display state reported by the native window.
enum WindowDisplayState: Sendable {
    /// Normal unminimised, unmaximised window state.
    case normal
    /// Minimised to the Dock, taskbar, or desktop panel.
    case minimized
    /// Maximised (on macOS: full screen or covering more than 90% of the visible screen area).
    case maximized
}
