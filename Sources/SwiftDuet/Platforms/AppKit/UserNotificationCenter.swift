import Foundation
import UserNotifications

// MARK: - UserNotifications + AppKit

extension UserNotifications {
    /// Returns the notifications of macOS's Notification Center.
    static func platformBackend() -> any UserNotificationBackend {
        UserNotificationCenter()
    }
}

// MARK: - UserNotificationCenter

/// Posts notifications through `UNUserNotificationCenter`, and hears the user's responses as its delegate.
///
/// `UNUserNotificationCenter.current()` raises an exception in a process outside a bundle, such as `swift run`'s, so
/// it's reached only through ``center``, which is `nil` there.
@MainActor
final class UserNotificationCenter: NSObject, UserNotificationBackend {
    /// The key of the notification's own data in `UNNotificationContent.userInfo`.
    nonisolated static let userInfoKey = "org.swiftduet.userInfo"

    /// Receives the user's responses, from ``start(applicationID:respond:)``.
    private var respond: (@MainActor @Sendable (UserNotificationResponse) -> Void)?

    /// The system's notification center, or `nil` if the application doesn't run from a bundle.
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else {
            return nil
        }
        return .current()
    }

    /// Returns ``center``, or throws if there is none.
    private func availableCenter() throws(UserNotificationError) -> UNUserNotificationCenter {
        guard let center else {
            throw .unavailable(.notBundled)
        }
        return center
    }

    /// Becomes the center's delegate, which macOS wants before the application finishes launching.
    func start(applicationID: String?, respond: @escaping @MainActor @Sendable (UserNotificationResponse) -> Void) {
        self.respond = respond
        center?.delegate = self
    }

    /// Asks the user to let the application show banners and make sounds; macOS remembers the first answer.
    func requestPermission(applicationID: String) async throws(UserNotificationError) -> Bool {
        let center = try availableCenter()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        }
        catch {
            // macOS throws this, instead of returning `false`, when notifications are off for the application.
            if (error as? UNError)?.code == .notificationsNotAllowed {
                return false
            }
            throw .failed("requestAuthorization: \(error.localizedDescription)")
        }
    }

    /// Posts `notification`, asking for permission first if the user hasn't answered yet.
    func post(_ notification: UserNotification, applicationID: String) async throws(UserNotificationError) {
        let center = try availableCenter()
        guard try await requestPermission(applicationID: applicationID) else {
            throw .denied
        }
        let content = try Self.content(of: notification)
        if let category = Self.category(for: notification.actions) {
            await register(category, in: center)
            content.categoryIdentifier = category.identifier
        }
        do {
            // Without a trigger, macOS shows it at once.
            try await center.add(UNNotificationRequest(identifier: notification.id, content: content, trigger: nil))
        }
        catch {
            throw .failed("UNUserNotificationCenter.add: \(error.localizedDescription)")
        }
    }

    /// Removes the notification with `id` from Notification Center.
    func remove(_ id: String, applicationID: String) async {
        center?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Removes all the application's notifications from Notification Center.
    func removeAll(applicationID: String) async {
        center?.removeAllDeliveredNotifications()
    }

    /// Gives a response to the application.
    fileprivate func receive(_ response: UserNotificationResponse) {
        respond?(response)
    }

    // MARK: Content

    /// The content of `notification` for macOS.
    static func content(of notification: UserNotification) throws(UserNotificationError)
    -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.appKit.subtitle ?? ""
        content.body = notification.body
        content.sound = notification.appKit.playsSound ? .default : nil
        content.interruptionLevel = switch notification.appKit.interruptionLevel {
        case .passive: .passive
        case .active: .active
        case .timeSensitive: .timeSensitive
        }
        content.userInfo = [userInfoKey: notification.userInfo]
        if let image = notification.appKit.image {
            content.attachments = try [attachment(of: image)]
        }
        return content
    }

    /// An attachment with a copy of the file at `image`, because macOS moves the file that it's given.
    private static func attachment(of image: URL) throws(UserNotificationError) -> UNNotificationAttachment {
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-\(image.lastPathComponent)")
        do {
            try FileManager.default.copyItem(at: image, to: copy)
            return try UNNotificationAttachment(identifier: "image", url: copy)
        }
        catch {
            try? FileManager.default.removeItem(at: copy)
            throw .failed("the image \(image.path) can't be attached: \(error.localizedDescription)")
        }
    }

    // MARK: Categories

    /// The category with buttons for `actions`, or `nil` if there are none. macOS takes a notification's buttons from
    /// a category that the application registers, so the same buttons always have the same category.
    static func category(for actions: [UserNotificationAction]) -> UNNotificationCategory? {
        guard !actions.isEmpty else {
            return nil
        }
        let texts = actions.flatMap { [$0.id, $0.title] }
        return UNNotificationCategory(
            identifier: texts.map { "\($0.utf8.count):\($0)" }.joined(),
            actions: actions.map { UNNotificationAction(identifier: $0.id, title: $0.title, options: [.foreground]) },
            intentIdentifiers: []
        )
    }

    /// Registers `category`, keeping those that the notifications still in Notification Center have, because
    /// registering replaces them all.
    private func register(_ category: UNNotificationCategory, in center: UNUserNotificationCenter) async {
        let categories = await center.notificationCategories()
        guard !categories.contains(where: { $0.identifier == category.identifier }) else {
            return
        }
        let inUse = await Set(center.deliveredNotifications().map(\.request.content.categoryIdentifier))
        center.setNotificationCategories(categories.filter { inUse.contains($0.identifier) }.union([category]))
        // The categories are set asynchronously, and reading them waits until they are.
        _ = await center.notificationCategories()
    }

    // MARK: Responses

    /// The response to give the application for `actionIdentifier`, or `nil` if the user dismissed the notification.
    nonisolated static func response(
        notificationID: String,
        actionIdentifier: String,
        userInfo: [AnyHashable: Any]
    ) -> UserNotificationResponse? {
        let action: UserNotificationResponse.Action
        switch actionIdentifier {
        case UNNotificationDismissActionIdentifier: return nil
        case UNNotificationDefaultActionIdentifier: action = .open
        default: action = .button(actionIdentifier)
        }
        return UserNotificationResponse(
            notificationID: notificationID,
            action: action,
            userInfo: userInfo[userInfoKey] as? [String: String] ?? [:]
        )
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension UserNotificationCenter: UNUserNotificationCenterDelegate {
    /// Shows a notification while the application is in front too, as the other platforms do.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    /// Gives the user's response to the application.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let response = Self.response(
            notificationID: response.notification.request.identifier,
            actionIdentifier: response.actionIdentifier,
            userInfo: response.notification.request.content.userInfo
        )
        if let response {
            Task { @MainActor in
                receive(response)
            }
        }
        completionHandler()
    }
}
