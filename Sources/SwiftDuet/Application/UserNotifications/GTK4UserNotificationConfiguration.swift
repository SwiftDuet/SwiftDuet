import Foundation

/// Settings of a ``UserNotification`` on Linux, the hints of the Desktop Notifications Specification or, in a Flatpak,
/// what the desktop's portal has in their place. A desktop may ignore any of them.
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
    ///
    /// In a Flatpak, the desktop gets a copy, made square with transparent margins, since it can't read the
    /// application's files.
    public var image: URL?
    /// Whether the notification may make a sound.
    ///
    /// In a Flatpak, the desktop decides unless its notification portal is of version 2 or later.
    public var playsSound = true
    /// How insistently the desktop shows it.
    public var urgency = Urgency.normal

    /// Creates the default settings.
    public init() {
    }
}
