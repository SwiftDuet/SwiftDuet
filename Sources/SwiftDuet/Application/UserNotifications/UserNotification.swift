import Foundation

// MARK: - UserNotification

/// A notification that the system shows to the user, outside the application's windows.
///
/// Post it with ``UserNotifications/post(_:)``, through ``Desktop/notifications``:
///
/// ```swift
/// let notification = UserNotification(
///     id: "export-42",
///     title: "Export finished",
///     body: "Holidays.mov is ready.",
///     actions: [UserNotificationAction(id: "reveal", title: "Show File")],
///     userInfo: ["path": file.path]
/// )
/// try await Desktop.shared.notifications.post(notification)
/// ```
///
/// When the user clicks the notification or one of its buttons, SwiftDuet calls
/// ``DesktopDelegate/didRespond(to:)`` with the notification's ``id`` and ``userInfo``. They are plain text rather than
/// closures because the user may respond after the application has quit, when macOS and Windows start it again.
///
/// Each platform's own settings are in ``appKit-swift.property``, ``win32-swift.property`` and
/// ``gtk-swift.property``; the modifiers ``image(_:)`` and ``playsSound(_:)`` change all of them.
public struct UserNotification: Sendable {
    /// The most buttons a notification can have on any platform, which is Windows's limit.
    public static let maximumActions = 5

    /// The notification's identifier. Posting another notification with the same identifier replaces this one.
    public var id: String
    /// The first line, in bold on most systems. It can't be empty.
    public var title: String
    /// The text under the title, or an empty string for none. It's plain text: markup is shown as it's written.
    public var body: String
    /// The buttons, in order, at most ``maximumActions``. Systems may show fewer, or none: some Linux desktops have no
    /// buttons, so don't make one the only way to do something.
    public var actions: [UserNotificationAction]
    /// The application's own data, which comes back in ``UserNotificationResponse/userInfo``.
    ///
    /// Keep it short, such as an identifier or a path: Windows refuses a notification with more than 5 KB in all, and
    /// carries this once for the notification and once more for each button.
    public var userInfo: [String: String]

    /// Settings for macOS.
    public var appKit = AppKitUserNotificationConfiguration()
    /// Settings for Windows.
    public var win32 = Win32UserNotificationConfiguration()
    /// Settings for Linux.
    public var gtk = GTK4UserNotificationConfiguration()

    /// Creates a notification.
    ///
    /// - Parameters:
    ///   - id: The identifier, by which the notification is replaced, removed and recognised in a response. A new one,
    ///   unlike any other, by default.
    ///   - title: The first line.
    ///   - body: The text under the title. None by default.
    ///   - actions: The buttons, in order, at most ``maximumActions``. None by default.
    ///   - userInfo: Data that comes back in the response. Empty by default.
    public init(
        id: String = UUID().uuidString,
        title: String,
        body: String = "",
        actions: [UserNotificationAction] = [],
        userInfo: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.actions = actions
        self.userInfo = userInfo
    }
}

// MARK: - Modifiers

public extension UserNotification {
    /// Shows an image with the notification, on every platform.
    ///
    /// - Parameter url: The URL of an image file, such as a PNG or a JPEG, or `nil` for none.
    /// - Returns: A copy of the notification with the image.
    func image(_ url: URL?) -> UserNotification {
        var copy = self
        copy.appKit.image = url
        copy.win32.image = url
        copy.gtk.image = url
        return copy
    }

    /// Sets whether the notification makes the system's sound, on every platform. It does by default, unless the
    /// user's settings silence it.
    ///
    /// - Parameter plays: Whether it makes a sound.
    /// - Returns: A copy of the notification with the setting.
    func playsSound(_ plays: Bool) -> UserNotification {
        var copy = self
        copy.appKit.playsSound = plays
        copy.win32.playsSound = plays
        copy.gtk.playsSound = plays
        return copy
    }

    /// Changes the settings for macOS.
    ///
    /// ```swift
    /// notification.appKit { $0.subtitle = "Holidays" }
    /// ```
    ///
    /// - Parameter change: Closure that changes the settings.
    /// - Returns: A copy of the notification with the changes.
    func appKit(_ change: (inout AppKitUserNotificationConfiguration) -> Void) -> UserNotification {
        var copy = self
        change(&copy.appKit)
        return copy
    }

    /// Changes the settings for Windows.
    ///
    /// - Parameter change: Closure that changes the settings.
    /// - Returns: A copy of the notification with the changes.
    func win32(_ change: (inout Win32UserNotificationConfiguration) -> Void) -> UserNotification {
        var copy = self
        change(&copy.win32)
        return copy
    }

    /// Changes the settings for Linux.
    ///
    /// - Parameter change: Closure that changes the settings.
    /// - Returns: A copy of the notification with the changes.
    func gtk(_ change: (inout GTK4UserNotificationConfiguration) -> Void) -> UserNotification {
        var copy = self
        change(&copy.gtk)
        return copy
    }
}

// MARK: - Rules

extension UserNotification {
    /// Says, for a message, which of the rules the notification breaks, or returns `nil` if it breaks none. The rules
    /// are the same on every platform.
    var problem: String? {
        if id.isEmpty {
            return "its id is empty"
        }
        if title.isEmpty {
            return "its title is empty"
        }
        if actions.count > Self.maximumActions {
            return "it has \(actions.count) actions, more than \(Self.maximumActions)"
        }
        if actions.contains(where: { $0.id.isEmpty || $0.title.isEmpty }) {
            return "one of its actions has an empty id or title"
        }
        if Set(actions.map(\.id)).count < actions.count {
            return "two of its actions have the same id"
        }
        return nil
    }
}

// MARK: - UserNotificationAction

/// A button of a ``UserNotification``.
public struct UserNotificationAction: Sendable, Hashable {
    /// The identifier that comes back in ``UserNotificationResponse/Action-swift.enum/button(_:)``. It can't be empty,
    /// nor the same as another button's in the notification.
    public var id: String
    /// The button's title. It can't be empty.
    public var title: String

    /// Creates a button.
    ///
    /// - Parameters:
    ///   - id: The identifier that the response has.
    ///   - title: The button's title.
    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

// MARK: - UserNotificationResponse

/// What the user did with a ``UserNotification``, given to ``DesktopDelegate/didRespond(to:)``.
public struct UserNotificationResponse: Sendable, Hashable {
    /// What the user clicked.
    public enum Action: Sendable, Hashable {
        /// The notification itself, and not one of its buttons.
        case open
        /// The button with this ``UserNotificationAction/id``.
        case button(String)
    }

    /// The ``UserNotification/id`` of the notification.
    public var notificationID: String
    /// What the user clicked.
    public var action: Action
    /// The ``UserNotification/userInfo`` of the notification.
    public var userInfo: [String: String]

    /// Creates a response, as SwiftDuet does when the user clicks, for testing a delegate.
    ///
    /// - Parameters:
    ///   - notificationID: The notification's identifier.
    ///   - action: What the user clicked.
    ///   - userInfo: The notification's own data. Empty by default.
    public init(notificationID: String, action: Action, userInfo: [String: String] = [:]) {
        self.notificationID = notificationID
        self.action = action
        self.userInfo = userInfo
    }
}
