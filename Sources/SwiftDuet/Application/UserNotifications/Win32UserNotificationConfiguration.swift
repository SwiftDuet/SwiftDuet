import Foundation

/// Settings of a ``UserNotification`` on Windows, those of a toast's XML.
public struct Win32UserNotificationConfiguration: Sendable, Hashable {
    /// The URL of an image file to show under the text, or `nil` for none.
    public var image: URL?
    /// Whether the notification makes the system's sound.
    public var playsSound = true
    /// Whether the notification stays on the screen until the user dismisses it, instead of a few seconds: the
    /// `reminder` scenario. Windows ignores it in a notification without buttons.
    public var staysOnScreen = false

    /// Creates the default settings.
    public init() {
    }
}
