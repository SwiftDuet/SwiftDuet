import Foundation

/// Settings of a ``UserNotification`` on macOS, those of `UNNotificationContent`.
public struct AppKitUserNotificationConfiguration: Sendable, Hashable {
    /// How insistently macOS shows a notification, as `UNNotificationInterruptionLevel`.
    public enum InterruptionLevel: Sendable, Hashable {
        /// Goes to Notification Center, without a banner or a sound.
        case passive
        /// Shows a banner, unless a Focus silences it.
        case active
        /// Shows a banner even during a Focus. The application needs the time-sensitive notifications entitlement;
        /// without it, macOS treats this as ``active``.
        case timeSensitive
    }

    /// A line between the title and the body, or `nil` for none.
    public var subtitle: String?
    /// The URL of an image file to show as a thumbnail, or `nil` for none.
    public var image: URL?
    /// Whether the notification makes the system's sound.
    public var playsSound = true
    /// How insistently macOS shows it.
    public var interruptionLevel = InterruptionLevel.active

    /// Creates the default settings.
    public init() {
    }
}
