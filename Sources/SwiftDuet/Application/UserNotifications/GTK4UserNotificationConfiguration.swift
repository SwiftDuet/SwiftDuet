import Foundation

/// Settings of a ``UserNotification`` on Linux, the hints of the Desktop Notifications Specification. A desktop may
/// ignore any of them.
public struct GTK4UserNotificationConfiguration: Sendable, Hashable {
    /// How insistently the desktop shows a notification.
    public enum Urgency: Sendable, Hashable {
        /// Can wait, such as a song that started.
        case low
        /// Ordinary.
        case normal
        /// Stays on the screen until the user dismisses it, such as a battery that's almost empty.
        case critical
    }

    /// The URL of an image file to show, or `nil` for none.
    public var image: URL?
    /// Whether the notification may make a sound.
    public var playsSound = true
    /// How insistently the desktop shows it.
    public var urgency = Urgency.normal

    /// Creates the default settings.
    public init() {
    }
}
