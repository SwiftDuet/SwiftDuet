// MARK: - UserNotificationError

/// Error thrown by ``Desktop/notifications`` when a notification can't be posted.
public enum UserNotificationError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The notification breaks a rule, such as having no title, or ``Desktop/applicationID`` isn't valid.
    ///
    /// It's a programming error, which stops the application in debug builds; release builds throw this.
    ///
    /// - Parameter message: The rule that was broken.
    case invalid(String)

    /// The user doesn't let the application show notifications. Only the user can change it, in the system's settings.
    ///
    /// Linux has no such answer, except from some portals, in a Flatpak: a desktop that silences the application says
    /// nothing.
    case denied

    /// The system can't show notifications for the application as it runs now.
    ///
    /// - Parameter reason: What is missing.
    case unavailable(UnavailableReason)

    /// The system refused the notification (also logged to ``SDLogger/swiftDuet``).
    ///
    /// - Parameter message: The system's error.
    case failed(String)

    /// Human-readable error description in English.
    public var description: String {
        switch self {
        case let .invalid(message):
            "the notification breaks the rules: \(message)"
        case .denied:
            "the user doesn't let the application show notifications"
        case let .unavailable(reason):
            "the system can't show notifications: \(reason)"
        case let .failed(message):
            "the system refused the notification: \(message)"
        }
    }
}

// MARK: - UnavailableReason

public extension UserNotificationError {
    /// What is missing for the system to show notifications, in ``UserNotificationError/unavailable(_:)``.
    ///
    /// Each platform produces only its own cases; Windows has none.
    enum UnavailableReason: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// On macOS, the application runs outside a bundle, as `swift run` does. Make one with `sd-cli bundle`.
        case notBundled

        /// On Linux, there's no D-Bus session bus, as in an SSH session.
        case noSessionBus

        /// On Linux, no program shows notifications: nothing implements `org.freedesktop.Notifications` or, in a
        /// Flatpak, the desktop's portal has no `org.freedesktop.portal.Notification`.
        case noNotificationServer

        /// Human-readable description in English.
        public var description: String {
            switch self {
            case .notBundled:
                "the application doesn't run from a bundle"
            case .noSessionBus:
                "there's no session bus"
            case .noNotificationServer:
                "there's no notification server on the session bus"
            }
        }
    }
}
