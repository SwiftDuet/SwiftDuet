import Foundation
import SwiftDuet

/// Demonstration window for ``Desktop/notifications``: posts, replaces and removes notifications under the lab's
/// identifier (`org.swiftduet.Lab`), and logs the user's responses.
///
/// On macOS, posting needs a bundle, so `swift run Lab` logs the error that says so.
@Exposed("Web/NotificationsWindow.js")
final class NotificationsWindow: LogWindow {
    /// The application's notifications.
    private var notifications: UserNotifications {
        Desktop.shared.notifications
    }

    /// HTML page hosting the notification controls and event log.
    override var page: any Page {
        LocalPage(lab: "notifications")
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Notifications",
            size: Size(width: 560, height: 620),
            position: .beside(window, .belowLeft, spacing: 16)
        )
    }

    /// Asks the user for permission.
    @Invocable func requestPermission() {
        Task {
            do {
                try await log("requestPermission() → \(notifications.requestPermission())")
            }
            catch {
                log("requestPermission() threw \(error)")
            }
        }
    }

    /// Posts a notification with the page's texts.
    ///
    /// - Parameters:
    ///   - id: The notification's identifier.
    ///   - title: The first line.
    ///   - body: The text under the title.
    ///   - hasButtons: Whether it has two buttons.
    ///   - hasImage: Whether it shows the lab's picture.
    ///   - playsSound: Whether it makes a sound.
    @Invocable func post(
        id: String,
        title: String,
        body: String,
        hasButtons: Bool,
        hasImage: Bool,
        playsSound: Bool
    ) {
        let buttons = [
            UserNotificationAction(id: "show", title: "Show"),
            UserNotificationAction(id: "later", title: "Later"),
        ]
        let notification = UserNotification(
            id: id,
            title: title,
            body: body,
            actions: hasButtons ? buttons : [],
            userInfo: ["posted": Date().formatted(date: .omitted, time: .standard)]
        )
        .image(hasImage ? Bundle.module.url(forResource: "ticket", withExtension: "png") : nil)
        .playsSound(playsSound)
        Task {
            do {
                try await notifications.post(notification)
                log("post(\"\(id)\") → done")
            }
            catch {
                log("post(\"\(id)\") threw \(error)")
            }
        }
    }

    /// Removes the notification with `id`.
    @Invocable func remove(id: String) {
        notifications.remove(id)
        log("remove(\"\(id)\")")
    }

    /// Removes all the lab's notifications.
    @Invocable func removeAll() {
        notifications.removeAll()
        log("removeAll()")
    }

    /// Logs a response that the delegate received, and comes to the front.
    func didRespond(to response: UserNotificationResponse) {
        let action = switch response.action {
        case .open: ".open"
        case let .button(id): ".button(\"\(id)\")"
        }
        log("didRespond(to:): \"\(response.notificationID)\", \(action), \(response.userInfo)")
        if isAttached {
            activate()
        }
        else {
            open()
        }
    }
}
