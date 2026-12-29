// MARK: - HotkeyError

/// Why a global hotkey doesn't work, as ``DesktopDelegate/didFailToRegister(_:error:)`` receives it.
public enum HotkeyError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Another application, or the system, already has the shortcut.
    ///
    /// Only Windows says it. On macOS, applications can share a shortcut, and on Linux the desktop answers with
    /// ``denied``.
    case taken

    /// No key of the user's keyboard types the shortcut's character by itself, or with Shift alone.
    case noKey

    /// The user, or the desktop, didn't give the application the hotkey, on Linux.
    case denied

    /// The desktop has no global hotkeys, on Linux: there's no D-Bus session bus, or the desktop's portal has no
    /// `org.freedesktop.portal.GlobalShortcuts`.
    case unavailable

    /// The system refused the hotkey for another reason.
    ///
    /// - Parameter message: The system's error.
    case failed(String)

    /// Human-readable error description in English.
    public var description: String {
        switch self {
        case .taken:
            "another application, or the system, already has the shortcut"
        case .noKey:
            "no key of the keyboard types the shortcut's character"
        case .denied:
            "the user or the desktop didn't allow the hotkey"
        case .unavailable:
            "the desktop has no global hotkeys"
        case let .failed(message):
            "the system refused the hotkey: \(message)"
        }
    }
}
