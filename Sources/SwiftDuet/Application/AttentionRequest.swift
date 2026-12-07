// MARK: - AttentionRequest

/// How insistently a window asks for the user's attention, with ``Window/requestAttention(_:)``.
///
/// Each platform draws attention in its own way, as its own applications do. On macOS, the application's icon in the
/// Dock bounces: once for an ``informational`` request, and until the application is activated for a ``critical`` one.
/// On Windows, the window's button in the taskbar flashes, then stays highlighted, and for a critical request the
/// window's title bar flashes too.
///
/// Either request ends when the user activates the application, on macOS, or the window, on Windows.
public enum AttentionRequest: Sendable, Hashable {
    /// Something happened that the user may want to know about, such as a download that finished.
    case informational
    /// Something needs the user, such as a question that the application can't go on without.
    case critical
}
