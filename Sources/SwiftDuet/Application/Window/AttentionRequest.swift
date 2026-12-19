// MARK: - AttentionRequest

/// Urgency level for requesting user attention on a window via ``Window/requestAttention(_:)``.
///
/// Each platform notifies the user using native conventions: on macOS, the Dock icon bounces once for
/// ``informational`` or repeatedly until activation for ``critical``; on Windows, the taskbar button flashes and stays
/// highlighted, and ``critical`` requests flash the title bar as well.
///
/// Either request stops when the user activates the application (macOS) or the window (Windows).
public enum AttentionRequest: Sendable, Hashable {
    /// Non-urgent notification that something completed, such as a finished download.
    case informational
    /// Urgent prompt requiring user action before continuing.
    case critical
}
