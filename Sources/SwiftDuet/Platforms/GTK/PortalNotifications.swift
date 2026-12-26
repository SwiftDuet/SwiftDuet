import CGTK
import Foundation
import Synchronization

// MARK: - PortalNotifications

/// Posts notifications through the desktop's portal, `org.freedesktop.portal.Notification`, which an application in a
/// Flatpak reaches without a permission.
///
/// Some versions of the portal tell every program on the bus of a click, not only the application that posted the
/// notification. So the portal knows a notification by a random name, and its buttons by their positions: what the
/// application calls them, and the notification's own data, stay in memory, and a click with an unknown name, on
/// another application's notification, is ignored.
///
/// The calls to the portal wait for its answer on a queue of their own, and its signals arrive on the GTK thread.
@MainActor
final class PortalNotifications: UserNotificationBackend {
    /// The portal's interface.
    nonisolated static let interface = "org.freedesktop.portal.Notification"
    /// The action that a click on the notification itself invokes.
    nonisolated static let defaultAction = "open"
    /// What the buttons' actions start with, before their positions. The portal's programs read an action as GLib does,
    /// which takes only letters, digits, `-` and `.`.
    nonisolated static let buttonPrefix = "button-"
    /// The longest side, in pixels, of an image that the portal takes.
    nonisolated static let maximumImageSide: Int32 = 512

    /// Runs the calls to the portal, one at a time.
    private nonisolated static let queue = DispatchQueue(label: "org.swiftduet.PortalNotifications")
    /// Relays the user's responses to the main actor.
    private let relay = EventRelay<UserNotificationResponse>()
    /// The notifications that this process posted.
    private let posted = PortalPostedNotifications()
    /// Whether the portal's signals reach ``relay``.
    private var isListening = false

    /// Keeps `respond` for the responses. The portal's signals are asked for only once a notification is posted.
    func start(applicationID: String?, respond: @escaping @MainActor @Sendable (UserNotificationResponse) -> Void) {
        relay.handle = respond
    }

    /// Returns `true`, since the portal has no permission to ask for.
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
            Self.show(notification, posted: posted)
        }
        try outcome.get()
    }

    /// Removes the notification with `id`, if this process posted it.
    func remove(_ id: String, applicationID: String) async {
        guard let name = posted.remove(id) else {
            return
        }
        await Self.perform {
            Self.withdraw([name])
        }
    }

    /// Removes all the notifications that this process posted.
    func removeAll(applicationID: String) async {
        let names = posted.removeAll()
        await Self.perform {
            Self.withdraw(names)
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

    /// Asks the portal to show `notification`.
    private nonisolated static func show(
        _ notification: UserNotification,
        posted: PortalPostedNotifications
    ) -> Result<Void, UserNotificationError> {
        let version: UInt32
        switch DesktopPortal.support(for: interface) {
        case let .version(number): version = number
        case .missing: return .failure(.unavailable(.noNotificationServer))
        case let .failed(message): return .failure(.failed(message))
        }
        // It's recorded first, so that no click is early.
        let (name, previous) = posted.insert(notification)
        let answer = DesktopPortal.call(
            "AddNotification",
            of: interface,
            DBusValue.tuple([
                DBusValue.string(name),
                content(of: notification, version: version, image: notification.gtk.image.flatMap(squareImage(at:))),
            ])
        )
        guard let reply = answer.reply else {
            posted.restore(previous, name: name)
            return .failure(
                answer.errorName == "org.freedesktop.portal.Error.NotAllowed"
                    ? .denied
                    : .failed("AddNotification: \(answer.message)")
            )
        }
        g_variant_unref(reply)
        return .success(())
    }

    /// Asks the portal to remove the notifications with `names`. One that's no longer there is no problem.
    private nonisolated static func withdraw(_ names: [String]) {
        for name in names {
            let parameters = DBusValue.tuple([DBusValue.string(name)])
            if let reply = DesktopPortal.call("RemoveNotification", of: interface, parameters).reply {
                g_variant_unref(reply)
            }
        }
    }

    // MARK: Parameters

    /// The portal's `a{sv}` for `notification`.
    ///
    /// - Parameters:
    ///   - notification: The notification to show.
    ///   - version: The version of the portal's interface. The first refuses a notification with a key that it doesn't
    ///     know, such as `sound`.
    ///   - image: The image to show, a square PNG, or `nil` for none.
    nonisolated static func content(
        of notification: UserNotification,
        version: UInt32,
        image: Data?
    ) -> OpaquePointer {
        let priority = switch notification.gtk.urgency {
        case .low: "low"
        case .normal: "normal"
        case .critical: "urgent"
        }
        var entries = [
            ("title", DBusValue.string(notification.title)),
            ("body", DBusValue.string(notification.body)),
            ("priority", DBusValue.string(priority)),
            ("default-action", DBusValue.string(defaultAction)),
        ]
        if !notification.actions.isEmpty {
            let buttons = notification.actions.enumerated().map { index, action in
                DBusValue.dictionary([
                    ("label", DBusValue.string(action.title)),
                    ("action", DBusValue.string("\(buttonPrefix)\(index)")),
                ])
            }
            entries.append(("buttons", DBusValue.array(of: "a{sv}", buttons)))
        }
        if version >= 2 {
            entries.append(("sound", DBusValue.string(notification.gtk.playsSound ? "default" : "silent")))
        }
        if let image {
            // A `GBytesIcon`, as GLib serialises it.
            let icon = DBusValue.tuple([DBusValue.string("bytes"), DBusValue.variant(DBusValue.bytes(image))])
            entries.append(("icon", icon))
        }
        return DBusValue.dictionary(entries)
    }

    /// The image file at `url` as the portal takes it: a PNG as wide as it's high, of at most ``maximumImageSide``.
    ///
    /// The image keeps its proportions, in the middle of a transparent square.
    ///
    /// - Returns: The PNG, or `nil`, with a warning, if the file can't be read.
    nonisolated static func squareImage(at url: URL) -> Data? {
        var error: UnsafeMutablePointer<GError>?
        var (width, height): (Int32, Int32) = (0, 0)
        // Only a size makes an image smaller, and it would make a small one larger too.
        guard url.isFileURL, gdk_pixbuf_get_file_info(url.path, &width, &height) != nil,
              let image = gdk_pixbuf_new_from_file_at_size(
                  url.path,
                  min(width, maximumImageSide),
                  min(height, maximumImageSide),
                  &error
              ) else {
            let reason = takeMessage(of: error) ?? "it isn't an image file"
            SDLogger.swiftDuet.warning("A notification is shown without its image, \(url.absoluteString): \(reason)")
            return nil
        }
        defer { g_object_unref(UnsafeMutableRawPointer(image)) }
        (width, height) = (gdk_pixbuf_get_width(image), gdk_pixbuf_get_height(image))
        let side = max(width, height)
        guard let square = gdk_pixbuf_new(GDK_COLORSPACE_RGB, 1, 8, side, side) else {
            return nil
        }
        defer { g_object_unref(UnsafeMutableRawPointer(square)) }
        gdk_pixbuf_fill(square, 0)
        gdk_pixbuf_copy_area(image, 0, 0, width, height, square, (side - width) / 2, (side - height) / 2)
        var bytes: UnsafeMutablePointer<gchar>?
        var count: gsize = 0
        guard gdk_pixbuf_save_to_bufferv(square, &bytes, &count, "png", nil, nil, &error) != 0, let bytes else {
            let reason = takeMessage(of: error) ?? ""
            SDLogger.swiftDuet.warning("A notification is shown without its image, \(url.absoluteString): \(reason)")
            return nil
        }
        defer { g_free(bytes) }
        return Data(bytes: bytes, count: Int(count))
    }

    // MARK: Signals

    /// Asks for the portal's signals, the first time, before the notification that they'll be about is posted. They
    /// arrive on the GTK thread, whose main context GLib runs, until the process exits.
    private func listen() {
        guard !isListening else {
            return
        }
        isListening = true
        let sink = PortalNotificationSink(posted: posted, respond: relay.sink())
        // Waiting makes sure that the bus hears of the subscription before it hears `AddNotification`.
        GTKThread.sync {
            _ = g_dbus_connection_signal_subscribe(
                DBus.sessionBus,
                DesktopPortal.service,
                Self.interface,
                "ActionInvoked",
                DesktopPortal.path,
                nil,
                CGTKDBusSignalNone,
                portalDidInvokeAction,
                Unmanaged.passRetained(sink).toOpaque(),
                nil
            )
        }
    }

    /// Handles the arguments of the portal's `ActionInvoked`, `(ssav)`, about any application's notification, on the
    /// GTK thread.
    fileprivate nonisolated static func receive(_ parameters: OpaquePointer, sink: PortalNotificationSink) {
        guard String(cString: g_variant_get_type_string(parameters)) == "(ssav)",
              let response = sink.posted.response(
                  to: DBusValue.string(in: parameters, at: 1),
                  of: DBusValue.string(in: parameters, at: 0)
              ) else {
            return
        }
        if let token = activationToken(in: parameters) {
            NotificationServer.activationToken = token
        }
        sink.respond(response)
    }

    /// The XDG activation token among the last of `ActionInvoked`'s arguments, `parameters`, or `nil` if the portal
    /// gave none. The portal gives it in a dictionary, whose position depends on the action.
    nonisolated static func activationToken(in parameters: OpaquePointer) -> String? {
        DBusValue.child(of: parameters, at: 2) { values in
            for index in 0 ..< DBusValue.count(of: values) {
                let token = DBusValue.child(of: values, at: index) { boxed -> String? in
                    let value = g_variant_get_variant(boxed)!
                    defer { g_variant_unref(value) }
                    return DBusValue.string(forKey: "activation-token", in: value)
                }
                if let token {
                    return token
                }
            }
            return nil
        }
    }
}

// MARK: - PortalPostedNotifications

/// The notifications that this process posted, by the random names that the portal knows them by. Safe to use from any
/// thread.
///
/// The portal doesn't say when a notification goes, so each stays until it's replaced or removed, or the process exits.
final class PortalPostedNotifications: Sendable {
    /// What a response needs of a notification.
    struct Notification: Equatable {
        /// The notification's identifier.
        let id: String
        /// The identifiers of its buttons, in order.
        let buttons: [String]
        /// The notification's own data.
        let userInfo: [String: String]
    }

    /// The notifications by name.
    private let notifications = Mutex<[String: Notification]>([:])

    /// Records `notification`, in place of the one with its identifier, whose name it takes.
    ///
    /// - Returns: The notification's name, and the one that it replaces, or `nil` if there's none.
    func insert(_ notification: UserNotification) -> (name: String, previous: Notification?) {
        notifications.withLock { notifications in
            let name = notifications.first { $0.value.id == notification.id }?.key ?? UUID().uuidString
            let previous = notifications[name]
            notifications[name] = Notification(
                id: notification.id,
                buttons: notification.actions.map(\.id),
                userInfo: notification.userInfo
            )
            return (name, previous)
        }
    }

    /// Puts `previous` back under `name`, or nothing if it's `nil`, when the portal refused the one that replaced it.
    func restore(_ previous: Notification?, name: String) {
        notifications.withLock { $0[name] = previous }
    }

    /// The response to `action` of the notification with `name`, or `nil` if this process posted none with that name,
    /// or it has no such action.
    func response(to action: String, of name: String) -> UserNotificationResponse? {
        guard let notification = notifications.withLock({ $0[name] }) else {
            return nil
        }
        let chosen: UserNotificationResponse.Action
        if action == PortalNotifications.defaultAction {
            chosen = .open
        }
        else if action.hasPrefix(PortalNotifications.buttonPrefix),
                let index = Int(action.dropFirst(PortalNotifications.buttonPrefix.count)),
                notification.buttons.indices.contains(index) {
            chosen = .button(notification.buttons[index])
        }
        else {
            return nil
        }
        return UserNotificationResponse(
            notificationID: notification.id,
            action: chosen,
            userInfo: notification.userInfo
        )
    }

    /// Forgets the notification with `id`, and returns its name, or `nil` if there's none.
    func remove(_ id: String) -> String? {
        notifications.withLock { notifications in
            guard let name = notifications.first(where: { $0.value.id == id })?.key else {
                return nil
            }
            notifications[name] = nil
            return name
        }
    }

    /// Forgets all the notifications, and returns their names.
    func removeAll() -> [String] {
        notifications.withLock { notifications in
            defer { notifications = [:] }
            return Array(notifications.keys)
        }
    }
}

// MARK: - PortalNotificationSink

/// What the handler of the portal's signal needs, for as long as the process runs.
private final class PortalNotificationSink: Sendable {
    /// The notifications that this process posted.
    let posted: PortalPostedNotifications
    /// Receives each response.
    let respond: @Sendable (UserNotificationResponse) -> Void

    /// Keeps `posted` and `respond`.
    init(posted: PortalPostedNotifications, respond: @escaping @Sendable (UserNotificationResponse) -> Void) {
        self.posted = posted
        self.respond = respond
    }
}

/// The `GDBusSignalCallback` of the portal's `ActionInvoked`, whose data is the retained ``PortalNotificationSink``.
private func portalDidInvokeAction(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ signal: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ data: gpointer?
) {
    guard let parameters, let data else {
        return
    }
    let sink = Unmanaged<PortalNotificationSink>.fromOpaque(data).takeUnretainedValue()
    PortalNotifications.receive(parameters, sink: sink)
}
