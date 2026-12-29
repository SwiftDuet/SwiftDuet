import Foundation

// MARK: - UserNotifications

/// The application's notifications: posts them to the system, and removes them.
///
/// Reached through ``Desktop/notifications``. It needs ``Desktop/applicationID``, given at startup:
///
/// ```swift
/// do {
///     try await Desktop.shared.notifications.post(
///         UserNotification(id: "sync", title: "Sync finished", body: "12 files were updated.")
///     )
/// } catch UserNotificationError.denied {
///     showHint("Notifications are off in the system's settings.")
/// }
/// ```
///
/// The user's clicks arrive at ``DesktopDelegate/didRespond(to:)``. The calls take effect one at a time, in the order
/// they are made, so a notification removed right after it's posted is removed.
///
/// - **macOS**: Notification Center. The application must run from a bundle, such as the one that `sd-cli bundle`
///   makes; with `swift run`, ``post(_:)`` throws ``UserNotificationError/unavailable(_:)``. macOS asks the user for
///   permission the first time. A click starts the application if it isn't running.
/// - **Windows**: toast notifications. The first one posted registers the application under
///   `HKEY_CURRENT_USER\Software\Classes`, by its ``Desktop/applicationID``, with the executable that runs. A click
///   starts the application if it isn't running, with `-ToastActivated` and `-Embedding` as arguments. In an MSIX
///   package, its manifest registers the application instead, for which ``Desktop/applicationID`` must be the `AppID`
///   of the `sd-cli bundle` profile.
/// - **Linux**: the desktop's notification server, on D-Bus, or, in a Flatpak, the desktop's portal, which needs no
///   permission. A click reaches the application only while it runs, and the desktop decides whether to show buttons.
@MainActor
public final class UserNotifications {
    /// Gives ``Desktop/applicationID``, read at each call.
    private let applicationID: @MainActor () -> String?
    /// The platform's notifications, or a test's.
    private let backend: any UserNotificationBackend
    /// Receives the user's responses.
    private let respond: @MainActor (UserNotificationResponse) -> Void
    /// Ends when the last call made so far does.
    private var lastCall: Task<Void, Never>?
    /// Whether the application has finished launching, so it can receive responses.
    private var isDelivering = false
    /// Responses that arrived before the application finished launching.
    private var waitingResponses: [UserNotificationResponse] = []

    /// Creates the application's notifications.
    ///
    /// - Parameters:
    ///   - applicationID: Gives the application's identifier.
    ///   - backend: The platform's notifications.
    ///   - respond: Receives the user's responses, once the application has finished launching.
    init(
        applicationID: @escaping @MainActor () -> String?,
        backend: any UserNotificationBackend,
        respond: @escaping @MainActor (UserNotificationResponse) -> Void
    ) {
        self.applicationID = applicationID
        self.backend = backend
        self.respond = respond
    }

    // MARK: Posting

    /// Asks the user for permission to show notifications, if the system asks and the user hasn't answered yet.
    ///
    /// Calling it is optional, since the first ``post(_:)`` asks too. Call it to ask at a moment when the user
    /// understands why, such as when they turn on reminders:
    ///
    /// ```swift
    /// areRemindersOn = try await Desktop.shared.notifications.requestPermission()
    /// ```
    ///
    /// Only macOS asks. Windows and Linux allow notifications unless the user turned them off, which Linux doesn't say.
    ///
    /// - Returns: Whether the user lets the application show notifications.
    /// - Throws: ``UserNotificationError/unavailable(_:)`` if the system can't show notifications, or
    /// ``UserNotificationError/failed(_:)`` if it can't say.
    public func requestPermission() async throws(UserNotificationError) -> Bool {
        let applicationID = try checkApplicationID()
        return try await call { [backend] () throws(UserNotificationError) in
            try await backend.requestPermission(applicationID: applicationID)
        }
    }

    /// Shows a notification, replacing the one with the same ``UserNotification/id``, if there is one.
    ///
    /// The first time, macOS asks the user for permission, and this waits for the answer. Returning means that the
    /// system took the notification, not that the user saw it: the system may silence it.
    ///
    /// - Parameter notification: The notification to show.
    /// - Throws: ``UserNotificationError/denied`` if the user doesn't let the application show notifications,
    /// ``UserNotificationError/unavailable(_:)`` if the system can't show them, or ``UserNotificationError/failed(_:)``
    /// if it refuses this one.
    public func post(_ notification: UserNotification) async throws(UserNotificationError) {
        let applicationID = try checkApplicationID()
        if let problem = notification.problem {
            let message = "The notification \"\(notification.id)\" can't be posted: \(problem)"
            programmingError(message)
            throw .invalid(message)
        }
        try await call { [backend] () throws(UserNotificationError) in
            try await backend.post(notification, applicationID: applicationID)
        }
    }

    // MARK: Removing

    /// Removes a notification from the screen and from the system's list of notifications, if it's still there.
    ///
    /// On Linux, only one that this run of the application posted can be removed.
    ///
    /// - Parameter id: The notification's ``UserNotification/id``.
    public func remove(_ id: String) {
        guard let applicationID = try? checkApplicationID() else {
            return
        }
        enqueue { [backend] in
            await backend.remove(id, applicationID: applicationID)
        }
    }

    /// Removes all the application's notifications from the screen and from the system's list of notifications.
    ///
    /// On Linux, only those that this run of the application posted can be removed.
    public func removeAll() {
        guard let applicationID = try? checkApplicationID() else {
            return
        }
        enqueue { [backend] in
            await backend.removeAll(applicationID: applicationID)
        }
    }

    // MARK: Responses

    /// Starts listening to the system for responses. The platforms call it in ``Desktop/run(prewarmsWebView:)``, before
    /// the application finishes launching.
    func start() {
        let applicationID = applicationID().flatMap { ApplicationIdentifier.isValid($0) ? $0 : nil }
        backend.start(applicationID: applicationID) { [weak self] response in
            self?.receive(response)
        }
    }

    /// Gives the application the responses that have arrived, and those that arrive from now on. The platforms call it
    /// once ``DesktopDelegate/didFinishLaunching()`` returns.
    func beginDelivering() {
        isDelivering = true
        let responses = waitingResponses
        waitingResponses = []
        responses.forEach(respond)
    }

    /// Gives `response` to the application, or keeps it until the application finishes launching.
    private func receive(_ response: UserNotificationResponse) {
        if isDelivering {
            respond(response)
        }
        else {
            waitingResponses.append(response)
        }
    }

    // MARK: Calls

    /// Returns the application's identifier, or logs a programming error and throws if it's missing or isn't valid.
    private func checkApplicationID() throws(UserNotificationError) -> String {
        let applicationID = applicationID()
        guard let applicationID, ApplicationIdentifier.isValid(applicationID) else {
            let message = "Desktop.shared.notifications was used, but Desktop.shared.applicationID can't name the "
                + "application: \(ApplicationIdentifier.problem(with: applicationID))"
            programmingError(message)
            throw .invalid(message)
        }
        return applicationID
    }

    /// Runs `work` after the calls made before it.
    ///
    /// - Returns: The task that runs it.
    @discardableResult
    private func enqueue<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let task = Task { [lastCall] in
            await lastCall?.value
            return await work()
        }
        lastCall = Task {
            _ = await task.value
        }
        return task
    }

    /// Runs `work` after the calls made before it, and returns its value or throws its error, logging the system's.
    private func call<Value: Sendable>(
        _ work: @escaping @MainActor () async throws(UserNotificationError) -> Value
    ) async throws(UserNotificationError) -> Value {
        let task = enqueue { () async -> Result<Value, UserNotificationError> in
            do throws(UserNotificationError) {
                return try await .success(work())
            }
            catch {
                return .failure(error)
            }
        }
        let outcome = await task.value
        if case let .failure(.failed(message)) = outcome {
            SDLogger.swiftDuet.warning("The system refused a notification: \(message)")
        }
        return try outcome.get()
    }
}

// MARK: - UserNotificationBackend

/// What each platform provides (`UserNotifications.platformBackend()`), or a test. The calls come one at a time, with a
/// valid application identifier and a notification that breaks no rule.
@MainActor
protocol UserNotificationBackend: AnyObject {
    /// Starts listening for responses, giving each to `respond`.
    ///
    /// - Parameters:
    ///   - applicationID: The application's identifier, or `nil` if it has no valid one, which is no error until it
    /// uses
    ///   notifications.
    ///   - respond: Receives each response.
    func start(applicationID: String?, respond: @escaping @MainActor @Sendable (UserNotificationResponse) -> Void)

    /// Asks the user for permission, where the system does.
    func requestPermission(applicationID: String) async throws(UserNotificationError) -> Bool

    /// Shows `notification`, or replaces the one with its identifier.
    func post(_ notification: UserNotification, applicationID: String) async throws(UserNotificationError)

    /// Removes the notification with `id`, if it's there.
    func remove(_ id: String, applicationID: String) async

    /// Removes all the application's notifications.
    func removeAll(applicationID: String) async
}
