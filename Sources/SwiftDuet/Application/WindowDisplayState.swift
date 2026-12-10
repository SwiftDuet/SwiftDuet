/// Whether a window is minimised, maximised or neither, as its native window last reported.
enum WindowDisplayState: Sendable {
    /// Neither minimised nor maximised.
    case normal
    /// Minimised: in the Dock, the taskbar or the panel.
    case minimized
    /// Maximised: on macOS, in full screen or covering more than 90% of its screen's available area.
    case maximized
}
