@testable import SwiftDuet
import Foundation
import Testing

// MARK: - Backend

/// Notifications in memory, which record the calls that reach the system.
@MainActor
private final class MemoryBackend: UserNotificationBackend {
    /// The calls, in order.
    var calls: [String] = []
    /// The error that ``post(_:applicationID:)`` throws, or `nil`.
    var failure: UserNotificationError?
    /// The application's identifier that ``start(applicationID:respond:)`` was given.
    var startedID: String??
    /// Receives responses, as the system's would.
    var respond: (@MainActor @Sendable (UserNotificationResponse) -> Void)?

    func start(applicationID: String?, respond: @escaping @MainActor @Sendable (UserNotificationResponse) -> Void) {
        startedID = .some(applicationID)
        self.respond = respond
    }

    func requestPermission(applicationID: String) async throws(UserNotificationError) -> Bool {
        calls.append("permission")
        return false
    }

    func post(_ notification: UserNotification, applicationID: String) async throws(UserNotificationError) {
        // Lets the calls made after this one run, if nothing keeps them waiting.
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        calls.append("post \(notification.id)")
        if let failure {
            throw failure
        }
    }

    func remove(_ id: String, applicationID: String) async {
        calls.append("remove \(id)")
    }

    func removeAll(applicationID: String) async {
        calls.append("removeAll")
    }
}

// MARK: - Calls

/// The rules of ``UserNotifications``, the same on every platform.
@MainActor
struct UserNotificationsTests {
    /// The system's notifications.
    private let backend = MemoryBackend()

    /// Notifications of the application `applicationID` over ``backend``.
    private func makeNotifications(
        applicationID: String? = "org.example.Editor",
        respond: @escaping @MainActor (UserNotificationResponse) -> Void = { _ in }
    ) -> UserNotifications {
        UserNotifications(applicationID: { applicationID }, backend: backend, respond: respond)
    }

    /// Without a valid identifier of the application, every call is a programming error that never reaches the system.
    @Test(arguments: [nil, "", "Editor"] as [String?])
    func invalidApplicationID(_ applicationID: String?) async {
        let notifications = makeNotifications(applicationID: applicationID)
        let recorder = ProgrammingErrorRecorder()
        await ProgrammingErrors.$recorder.withValue(recorder) {
            await #expect(throws: UserNotificationError.self) {
                try await notifications.post(UserNotification(title: "Title"))
            }
            await #expect(throws: UserNotificationError.self) { try await notifications.requestPermission() }
            notifications.remove("id")
            notifications.removeAll()
        }
        #expect(recorder.messages.count == 4)
        #expect(recorder.messages.allSatisfy { $0.contains("Desktop.shared.applicationID") })
        #expect(backend.calls.isEmpty)
    }

    /// A notification that breaks a rule is a programming error that never reaches the system.
    @Test(arguments: [
        UserNotification(id: "", title: "Title"),
        UserNotification(title: ""),
        UserNotification(title: "Title", actions: [UserNotificationAction(id: "", title: "Open")]),
        UserNotification(title: "Title", actions: [UserNotificationAction(id: "open", title: "")]),
        UserNotification(title: "Title", actions: ["A", "B"].map { UserNotificationAction(id: "same", title: $0) }),
        UserNotification(
            title: "Title",
            actions: (1 ... 6).map { UserNotificationAction(id: "\($0)", title: "\($0)") }
        ),
    ])
    func invalidNotification(_ notification: UserNotification) async {
        let notifications = makeNotifications()
        let recorder = ProgrammingErrorRecorder()
        await ProgrammingErrors.$recorder.withValue(recorder) {
            await #expect(throws: UserNotificationError.self) { try await notifications.post(notification) }
        }
        #expect(recorder.messages.count == 1)
        #expect(backend.calls.isEmpty)
    }

    /// A removal made while a notification is being posted waits for it.
    @Test func removingWaitsForPosting() async throws {
        let notifications = makeNotifications()
        let post = Task {
            try await notifications.post(UserNotification(id: "a", title: "A"))
        }
        await Task.yield()
        notifications.remove("a")
        try await post.value
        _ = try await notifications.requestPermission()
        #expect(backend.calls == ["post a", "remove a", "permission"])
    }

    /// The system's errors reach the caller, and don't stop the calls after them.
    @Test func errors() async throws {
        let notifications = makeNotifications()
        backend.failure = .denied
        await #expect(throws: UserNotificationError.denied) {
            try await notifications.post(UserNotification(id: "a", title: "A"))
        }
        backend.failure = nil
        try await notifications.post(UserNotification(id: "b", title: "B"))
        #expect(backend.calls == ["post a", "post b"])
    }

    /// A response that arrives before the application finishes launching waits until then.
    @Test func responsesWaitForLaunch() {
        var responses: [String] = []
        let notifications = makeNotifications { responses.append($0.notificationID) }
        notifications.start()
        backend.respond?(UserNotificationResponse(notificationID: "early", action: .open))
        #expect(responses.isEmpty)
        notifications.beginDelivering()
        #expect(responses == ["early"])
        backend.respond?(UserNotificationResponse(notificationID: "late", action: .open))
        #expect(responses == ["early", "late"])
    }

    /// An application that doesn't use notifications needs no identifier to start.
    @Test func startingWithoutAnApplicationID() {
        makeNotifications(applicationID: nil).start()
        #expect(backend.startedID == .some(nil))
    }

    /// A modifier of every platform's settings changes them all.
    @Test func modifiers() {
        let image = URL(fileURLWithPath: "/tmp/image.png")
        let notification = UserNotification(title: "Title").image(image).playsSound(false)
            .appKit { $0.subtitle = "Subtitle" }
        #expect([notification.appKit.image, notification.win32.image, notification.gtk.image] == [image, image, image])
        #expect(!notification.appKit.playsSound && !notification.win32.playsSound && !notification.gtk.playsSound)
        #expect(notification.appKit.subtitle == "Subtitle")
    }
}

// MARK: - Toasts

/// What Windows is given for a notification, tested on every platform.
struct ToastTests {
    /// Text is escaped, and the parts that the notification doesn't have are left out.
    @Test func plainXML() {
        let xml = Toast.xml(for: UserNotification(id: "1", title: "A & <B>\u{1}"))
        #expect(
            xml == "<toast launch=\"{&quot;id&quot;:&quot;1&quot;,&quot;userInfo&quot;:{}}\"><visual>"
                + "<binding template=\"ToastGeneric\"><text>A &amp; &lt;B&gt;</text></binding></visual></toast>"
        )
    }

    /// The body, the image, the buttons and Windows's own settings are in the XML.
    @Test func fullXML() {
        let notification = UserNotification(
            id: "1",
            title: "Title",
            body: "Body",
            actions: [UserNotificationAction(id: "show", title: "Show \"it\"")]
        )
        .image(URL(string: "file:///C:/image.png"))
        .playsSound(false)
        .win32 { $0.staysOnScreen = true }
        let xml = Toast.xml(for: notification)
        #expect(xml.contains(" scenario=\"reminder\">"))
        #expect(xml.contains("<text>Title</text><text>Body</text><image src=\"file:///C:/image.png\"/></binding>"))
        #expect(xml.contains("<actions><action content=\"Show &quot;it&quot;\" arguments=\"{&quot;action&quot;:"))
        #expect(xml.hasSuffix("</actions><audio silent=\"true\"/></toast>"))
    }

    /// The argument of a click gives back the notification, the button and the application's data.
    @Test func arguments() {
        let notification = UserNotification(
            id: "ação \"1\"",
            title: "Title",
            actions: [UserNotificationAction(id: "show", title: "Show")],
            userInfo: ["path": "/a & b\n"]
        )
        #expect(Self.arguments(in: Toast.xml(for: notification)).map(Toast.response(from:)) == [
            UserNotificationResponse(notificationID: "ação \"1\"", action: .open, userInfo: ["path": "/a & b\n"]),
            UserNotificationResponse(
                notificationID: "ação \"1\"",
                action: .button("show"),
                userInfo: ["path": "/a & b\n"]
            ),
        ])
    }

    /// The unescaped values of the `launch` and `arguments` attributes in `xml`.
    private static func arguments(in xml: String) -> [String] {
        xml.components(separatedBy: "<").compactMap { element in
            let parts = element.components(separatedBy: "\"")
            guard let index = parts.firstIndex(where: { $0.hasSuffix(" launch=") || $0.hasSuffix(" arguments=") }) else {
                return nil
            }
            return parts[index + 1]
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
    }

    /// An argument that SwiftDuet didn't write is no response.
    @Test func foreignArgument() {
        #expect(Toast.response(from: "action=open") == nil)
    }

    /// Tags fit in the 16 characters of the first versions of Windows 10, and differ.
    @Test func tags() {
        #expect(Toast.tag(for: "export-42").count == 16)
        #expect(Toast.tag(for: "export-42") == Toast.tag(for: "export-42"))
        #expect(Toast.tag(for: "export-42") != Toast.tag(for: "export-43"))
    }

    /// The activator's identifier is a UUID of version 8, of the application's own, that never changes: Windows keeps
    /// it in the registry between runs.
    @Test func activatorID() throws {
        let identifier = Toast.activatorID(applicationID: "org.example.Editor")
        #expect(identifier.hasPrefix("{") && identifier.hasSuffix("}"))
        let uuid = try #require(UUID(uuidString: String(identifier.dropFirst().dropLast())))
        #expect(uuid.uuid.6 >> 4 == 8)
        #expect(uuid.uuid.8 >> 6 == 0b10)
        #expect(identifier != Toast.activatorID(applicationID: "org.example.Other"))
    }

    /// The options with which Windows starts the application for a click aren't files to open.
    @Test func launchOptionsAreNotFiles() {
        let urls = LaunchArguments.urls(
            fromArguments: [Toast.launchOption, "-Embedding"],
            currentDirectory: URL(fileURLWithPath: "/")
        )
        #expect(urls.isEmpty)
    }
}
