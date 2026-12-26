import CGTK
import Foundation
import Synchronization

// MARK: - UserNotifications + GTK

extension UserNotifications {
    /// Returns the notifications of the desktop's notification server or, in a Flatpak, whose sandbox doesn't reach it,
    /// those of the desktop's portal.
    static func platformBackend() -> any UserNotificationBackend {
        Sandbox.isFlatpak ? PortalNotifications() : NotificationServer()
    }
}

// MARK: - NotificationServer

/// Posts notifications to the desktop's server, `org.freedesktop.Notifications` on the session bus, by the Desktop
/// Notifications Specification.
///
/// The calls to the server wait for its answer on a queue of their own, and its signals arrive on the GTK thread.
@MainActor
final class NotificationServer: UserNotificationBackend {
    /// The server's bus name, which its interface has too.
    nonisolated static let service = "org.freedesktop.Notifications"
    /// The server's object path.
    nonisolated static let path = "/org/freedesktop/Notifications"
    /// The key of the action that a click on the notification itself invokes.
    nonisolated static let defaultAction = "default"
    /// What the keys of the buttons start with, so that none is ``defaultAction``.
    nonisolated static let buttonPrefix = "button:"
    /// The sound of a notification, by its name in the freedesktop.org Sound Naming Specification.
    nonisolated static let sound = "message-new-instant"

    /// Runs the calls to the server, one at a time.
    private nonisolated static let queue = DispatchQueue(label: "org.swiftduet.UserNotifications")
    /// Relays the user's responses to the main actor.
    private let relay = EventRelay<UserNotificationResponse>()
    /// The notifications that the server may still tell of.
    private let posted = PostedNotifications()
    /// Whether the server's signals reach ``relay``.
    private var isListening = false

    /// Keeps `respond` for the responses. The server's signals are asked for only once a notification is posted.
    func start(applicationID: String?, respond: @escaping @MainActor @Sendable (UserNotificationResponse) -> Void) {
        relay.handle = respond
    }

    /// Returns `true`, since the specification has no permission to ask for.
    func requestPermission(applicationID: String) async throws(UserNotificationError) -> Bool {
        guard DBus.sessionBus != nil else {
            throw .unavailable(.noSessionBus)
        }
        return true
    }

    /// Shows `notification`, or replaces the one with its identifier that this process posted.
    func post(_ notification: UserNotification, applicationID: String) async throws(UserNotificationError) {
        guard DBus.sessionBus != nil else {
            throw .unavailable(.noSessionBus)
        }
        listen()
        let posted = posted
        let outcome = await Self.perform { () -> Result<Void, UserNotificationError> in
            Self.show(notification, applicationID: applicationID, posted: posted)
        }
        try outcome.get()
    }

    /// Closes the notification with `id`, if this process posted it.
    func remove(_ id: String, applicationID: String) async {
        guard let number = posted.remove(id) else {
            return
        }
        await Self.perform {
            Self.close([number])
        }
    }

    /// Closes all the notifications that this process posted.
    func removeAll(applicationID: String) async {
        let numbers = posted.removeAll()
        await Self.perform {
            Self.close(numbers)
        }
    }

    /// Runs `work` on ``queue`` and returns its value.
    private nonisolated static func perform<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    // MARK: Calls

    /// Calls `method` of the server, which the bus starts if it isn't running.
    ///
    /// - Returns: The reply, which the caller must unref, or the error's message.
    private nonisolated static func call(
        _ method: String,
        _ parameters: OpaquePointer?
    ) -> (reply: OpaquePointer?, problem: String?) {
        var error: UnsafeMutablePointer<GError>?
        let reply = g_dbus_connection_call_sync(
            DBus.sessionBus,
            service,
            path,
            service,
            method,
            parameters,
            nil,
            CGTKDBusCallNone,
            5000,
            nil,
            &error
        )
        return (reply, takeMessage(of: error))
    }

    /// Whether a program owns the server's name on the bus.
    private nonisolated static var hasServer: Bool {
        guard let bus = DBus.sessionBus,
              let reply = DBus.callBus(bus, "NameHasOwner", DBusValue.tuple([DBusValue.string(service)])) else {
            return false
        }
        defer { g_variant_unref(reply) }
        return DBusValue.child(of: reply, at: 0) { g_variant_get_boolean($0) != 0 }
    }

    /// Asks the server to show `notification`, and records the number that it gives.
    private nonisolated static func show(
        _ notification: UserNotification,
        applicationID: String,
        posted: PostedNotifications
    ) -> Result<Void, UserNotificationError> {
        let answer = call("GetCapabilities", nil)
        guard let list = answer.reply else {
            return .failure(hasServer ? .failed(answer.problem ?? "") : .unavailable(.noNotificationServer))
        }
        let capabilities = Set(DBusValue.strings(in: list, at: 0))
        g_variant_unref(list)

        let (reply, problem) = call(
            "Notify",
            parameters(
                for: notification,
                applicationID: applicationID,
                replacing: posted.number(of: notification.id),
                capabilities: capabilities
            )
        )
        guard let reply else {
            return .failure(.failed("Notify: \(problem ?? "")"))
        }
        posted.insert(notification, number: DBusValue.uint32(in: reply, at: 0))
        g_variant_unref(reply)
        return .success(())
    }

    /// Asks the server to close the notifications with `numbers`. One that's no longer there is no problem.
    private nonisolated static func close(_ numbers: [UInt32]) {
        for number in numbers {
            if let reply = call("CloseNotification", DBusValue.tuple([DBusValue.uint32(number)])).reply {
                g_variant_unref(reply)
            }
        }
    }

    // MARK: Parameters

    /// The arguments of `Notify`, `(susssasa{sv}i)`, for `notification`.
    ///
    /// - Parameters:
    ///   - notification: The notification to show.
    ///   - applicationID: The application's identifier, which names its `.desktop` file.
    ///   - number: The server's number of the notification to replace, or `0` for none.
    ///   - capabilities: What the server can do.
    nonisolated static func parameters(
        for notification: UserNotification,
        applicationID: String,
        replacing number: UInt32,
        capabilities: Set<String>
    ) -> OpaquePointer {
        var actions: [String] = []
        // Some servers without buttons show a notification with actions as a dialog, so they get none.
        if capabilities.contains("actions") {
            actions = [defaultAction, PlatformApplication.name]
                + notification.actions.flatMap { [buttonPrefix + $0.id, $0.title] }
        }
        let urgency: UInt8 = switch notification.gtk.urgency {
        case .low: 0
        case .normal: 1
        case .critical: 2
        }
        var hints = [
            ("desktop-entry", DBusValue.string(applicationID)),
            ("urgency", g_variant_new_byte(urgency)!),
        ]
        if notification.gtk.playsSound {
            // GNOME makes no sound unless it's given one.
            hints.append(("sound-name", DBusValue.string(sound)))
        }
        else {
            hints.append(("suppress-sound", DBusValue.bool(true)))
        }
        if let image = notification.gtk.image {
            hints.append(("image-path", DBusValue.string(image.absoluteString)))
        }
        return DBusValue.tuple([
            DBusValue.string(PlatformApplication.name),
            DBusValue.uint32(number),
            DBusValue.string(""),
            DBusValue.string(notification.title),
            DBusValue.string(capabilities.contains("body-markup") ? escape(notification.body) : notification.body),
            DBusValue.strings(actions),
            DBusValue.dictionary(hints),
            // The server decides how long the notification stays.
            DBusValue.int32(-1),
        ])
    }

    /// Escapes `text` for a server that reads markup in a notification's body.
    private nonisolated static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Signals

    /// The most recent XDG activation token that the server, or the portal (``PortalNotifications``), gave with a
    /// click. Used only on the GTK thread.
    nonisolated(unsafe) static var activationToken: String?

    /// Returns the activation token of the last click and forgets it, so that the next window to be activated can take
    /// the focus. Called on the GTK thread.
    nonisolated static func takeActivationToken() -> String? {
        activationToken.take()
    }

    /// Asks for the server's signals, the first time, before the notification that they'll be about is posted. They
    /// arrive on the GTK thread, whose main context GLib runs, until the process exits.
    private func listen() {
        guard !isListening else {
            return
        }
        isListening = true
        let sink = NotificationSink(posted: posted, respond: relay.sink())
        // Waiting makes sure that the bus hears of the subscription before it hears `Notify`.
        GTKThread.sync {
            _ = g_dbus_connection_signal_subscribe(
                DBus.sessionBus,
                Self.service,
                Self.service,
                nil,
                Self.path,
                nil,
                CGTKDBusSignalNone,
                serverDidSignal,
                Unmanaged.passRetained(sink).toOpaque(),
                nil
            )
        }
    }

    /// Handles the server's signal `name`, about any application's notification, on the GTK thread.
    fileprivate nonisolated static func receive(_ name: String, _ parameters: OpaquePointer, sink: NotificationSink) {
        guard DBusValue.count(of: parameters) == 2 else {
            return
        }
        let number = DBusValue.uint32(in: parameters, at: 0)
        guard let notification = sink.posted[number] else {
            return
        }
        switch name {
        case "ActivationToken":
            // It comes before the `ActionInvoked` that it's for.
            activationToken = DBusValue.string(in: parameters, at: 1)
        case "ActionInvoked":
            if let action = action(forKey: DBusValue.string(in: parameters, at: 1)) {
                sink.respond(
                    UserNotificationResponse(
                        notificationID: notification.id,
                        action: action,
                        userInfo: notification.userInfo
                    )
                )
            }
        case "NotificationClosed":
            // Some servers keep one that expired, reason 1, in a list where the user can still click it.
            if DBusValue.uint32(in: parameters, at: 1) != 1 {
                sink.posted.remove(number: number)
            }
        default:
            break
        }
    }

    /// What the user clicked, from the `key` of the action invoked, or `nil` if SwiftDuet didn't give that key.
    nonisolated static func action(forKey key: String) -> UserNotificationResponse.Action? {
        if key == defaultAction {
            return .open
        }
        return key.hasPrefix(buttonPrefix) ? .button(String(key.dropFirst(buttonPrefix.count))) : nil
    }
}

// MARK: - PostedNotifications

/// The notifications that this process posted, by the numbers that the server gave them. Safe to use from any thread.
final class PostedNotifications: Sendable {
    /// What a response needs of a notification.
    struct Notification {
        /// The notification's identifier.
        let id: String
        /// The notification's own data.
        let userInfo: [String: String]
    }

    /// The notifications by number.
    private let notifications = Mutex<[UInt32: Notification]>([:])

    /// The notification with the server's `number`, or `nil` if this process didn't post it.
    subscript(number: UInt32) -> Notification? {
        notifications.withLock { $0[number] }
    }

    /// The server's number of the notification with `id`, or `0`, which the server gives to none.
    func number(of id: String) -> UInt32 {
        notifications.withLock { notifications in
            notifications.first { $0.value.id == id }?.key ?? 0
        }
    }

    /// Records `notification` with the server's `number`, in place of the one with its identifier.
    func insert(_ notification: UserNotification, number: UInt32) {
        notifications.withLock { notifications in
            notifications = notifications.filter { $0.value.id != notification.id }
            notifications[number] = Notification(id: notification.id, userInfo: notification.userInfo)
        }
    }

    /// Forgets the notification with the server's `number`.
    func remove(number: UInt32) {
        notifications.withLock { $0[number] = nil }
    }

    /// Forgets the notification with `id`, and returns its number, or `nil` if there's none.
    func remove(_ id: String) -> UInt32? {
        let number = number(of: id)
        guard number != 0 else {
            return nil
        }
        remove(number: number)
        return number
    }

    /// Forgets all the notifications, and returns their numbers.
    func removeAll() -> [UInt32] {
        notifications.withLock { notifications in
            defer { notifications = [:] }
            return Array(notifications.keys)
        }
    }
}

// MARK: - NotificationSink

/// What the handler of the server's signals needs, for as long as the process runs.
private final class NotificationSink: Sendable {
    /// The notifications that this process posted.
    let posted: PostedNotifications
    /// Receives each response.
    let respond: @Sendable (UserNotificationResponse) -> Void

    /// Keeps `posted` and `respond`.
    init(posted: PostedNotifications, respond: @escaping @Sendable (UserNotificationResponse) -> Void) {
        self.posted = posted
        self.respond = respond
    }
}

/// The `GDBusSignalCallback` of the notification server's signals, whose data is the retained ``NotificationSink``.
private func serverDidSignal(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ signal: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ data: gpointer?
) {
    guard let signal, let parameters, let data else {
        return
    }
    let sink = Unmanaged<NotificationSink>.fromOpaque(data).takeUnretainedValue()
    NotificationServer.receive(String(cString: signal), parameters, sink: sink)
}
