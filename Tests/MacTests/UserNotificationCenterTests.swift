@testable import SwiftDuet
import Foundation
import Testing
import UserNotifications

/// What macOS's Notification Center is given for a notification, and what a click gives back.
@MainActor
struct UserNotificationCenterTests {
    @Test func content() throws {
        let notification = UserNotification(title: "Title", body: "Body", userInfo: ["path": "/a"])
            .playsSound(false)
            .appKit {
                $0.subtitle = "Subtitle"
                $0.interruptionLevel = .passive
            }
        let content = try UserNotificationCenter.content(of: notification)
        #expect(content.title == "Title")
        #expect(content.subtitle == "Subtitle")
        #expect(content.body == "Body")
        #expect(content.sound == nil)
        #expect(content.interruptionLevel == .passive)
        #expect(content.userInfo[UserNotificationCenter.userInfoKey] as? [String: String] == ["path": "/a"])
    }

    @Test func anImageThatIsNotThereIsRefused() {
        let notification = UserNotification(title: "Title").image(URL(fileURLWithPath: "/nowhere/image.png"))
        #expect(throws: UserNotificationError.self) { try UserNotificationCenter.content(of: notification) }
    }

    @Test func theSameButtonsHaveTheSameCategory() throws {
        let show = UserNotificationAction(id: "show", title: "Show")
        let hide = UserNotificationAction(id: "hide", title: "Hide")
        let category = try #require(UserNotificationCenter.category(for: [show, hide]))
        #expect(category.actions.map(\.identifier) == ["show", "hide"])
        #expect(category.actions.map(\.title) == ["Show", "Hide"])
        #expect(category.identifier == UserNotificationCenter.category(for: [show, hide])?.identifier)
        #expect(category.identifier != UserNotificationCenter.category(for: [hide, show])?.identifier)
        #expect(UserNotificationCenter.category(for: []) == nil)
    }

    @Test func responses() {
        let userInfo = [UserNotificationCenter.userInfoKey: ["path": "/a"]]
        #expect(
            response(UNNotificationDefaultActionIdentifier, userInfo)
                == UserNotificationResponse(notificationID: "1", action: .open, userInfo: ["path": "/a"])
        )
        #expect(
            response("show", [:]) == UserNotificationResponse(notificationID: "1", action: .button("show"))
        )
        #expect(response(UNNotificationDismissActionIdentifier, userInfo) == nil)
    }

    /// Outside a bundle, as these tests run, posting says so instead of raising the system's exception.
    @Test func postingOutsideABundle() async {
        let center = UserNotificationCenter()
        center.start(applicationID: "org.example.Editor") { _ in }
        await #expect(throws: UserNotificationError.unavailable(.notBundled)) {
            try await center.post(UserNotification(title: "Title"), applicationID: "org.example.Editor")
        }
        await center.removeAll(applicationID: "org.example.Editor")
    }

    /// The response to a click on the notification `1`.
    private func response(_ action: String, _ userInfo: [AnyHashable: Any]) -> UserNotificationResponse? {
        UserNotificationCenter.response(notificationID: "1", actionIdentifier: action, userInfo: userInfo)
    }
}
