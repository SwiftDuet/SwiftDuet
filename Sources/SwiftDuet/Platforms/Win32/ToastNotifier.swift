import Foundation
import Synchronization
import WindowsLayer

// MARK: - UserNotifications + Win32

extension UserNotifications {
    /// Returns the notifications of Windows, which it calls toasts.
    static func platformBackend() -> any UserNotificationBackend {
        ToastNotifier()
    }
}

// MARK: - ToastNotifier

/// Posts notifications as Windows's toasts, and hears the user's clicks through COM.
///
/// Windows knows an application outside a package by what ``ToastRegistration`` writes in the registry, which happens
/// only once the application posts a notification. From then on, each run listens for clicks from the start, since a
/// click on a notification of an earlier run may be what started it. An application in an MSIX package is known by the
/// package's manifest instead, writes nothing, and listens from the start of every run.
@MainActor
final class ToastNotifier: UserNotificationBackend {
    /// Runs the calls to the layer, which wait for the windows thread, away from the main actor.
    private nonisolated static let queue = DispatchQueue(label: "org.swiftduet.UserNotifications")
    /// Receives the user's responses, on the main actor; the layer's callback has no context to carry it.
    fileprivate nonisolated static let handler = Mutex<(@MainActor @Sendable (UserNotificationResponse) -> Void)?>(nil)

    /// Whether the application runs from an MSIX package, whose identity its notifications have.
    private nonisolated static let isPackaged = WLIsPackaged()

    /// Whether this run has registered the application and listens for clicks.
    private var isRegistered = false

    /// Keeps `respond` and, if an earlier run may have posted notifications, listens for clicks on them.
    func start(applicationID: String?, respond: @escaping @MainActor @Sendable (UserNotificationResponse) -> Void) {
        Self.handler.withLock { $0 = respond }
        guard let applicationID, Self.mayHavePosted(applicationID) else {
            return
        }
        do {
            try register(applicationID)
        }
        catch {
            SDLogger.swiftDuet.warning("The clicks on the application's notifications can't be received: \(error)")
        }
    }

    /// Returns whether the user lets the application show notifications. Windows asks nothing.
    func requestPermission(applicationID: String) async throws(UserNotificationError) -> Bool {
        try register(applicationID)
        return await Self.perform {
            var isEnabled = true
            let memory = LayerMemory()
            let result = withExtendedLifetime(memory) {
                WLGetToastsEnabled(memory.text(Self.layerID(applicationID)), &isEnabled)
            }
            // Windows may not know the setting of an application that hasn't shown a notification yet, whose
            // notifications are allowed.
            return result < 0 || isEnabled
        }
    }

    /// Shows `notification` as a toast, or replaces the one with its identifier.
    func post(_ notification: UserNotification, applicationID: String) async throws(UserNotificationError) {
        guard try await requestPermission(applicationID: applicationID) else {
            throw .denied
        }
        let xml = Toast.xml(for: notification)
        let tag = Toast.tag(for: notification.id)
        let result = await Self.perform {
            let memory = LayerMemory()
            return withExtendedLifetime(memory) {
                WLShowToast(
                    memory.text(Self.layerID(applicationID)),
                    memory.text(xml),
                    memory.text(tag),
                    memory.text(Toast.group)
                )
            }
        }
        if result < 0 {
            throw .failed("IToastNotifier.Show: \(WindowsError(result: result))")
        }
    }

    /// Removes the toast of the notification with `id`.
    func remove(_ id: String, applicationID: String) async {
        let tag = Toast.tag(for: id)
        await Self.removeToasts(of: applicationID) {
            let memory = LayerMemory()
            return withExtendedLifetime(memory) {
                WLRemoveToast(memory.text(Self.layerID(applicationID)), memory.text(tag), memory.text(Toast.group))
            }
        }
    }

    /// Removes all the application's toasts.
    func removeAll(applicationID: String) async {
        await Self.removeToasts(of: applicationID) {
            let memory = LayerMemory()
            return withExtendedLifetime(memory) {
                WLRemoveAllToasts(memory.text(Self.layerID(applicationID)))
            }
        }
    }

    /// The identifier by which the layer names the application: none in a package, which has its own.
    private nonisolated static func layerID(_ applicationID: String) -> String? {
        isPackaged ? nil : applicationID
    }

    /// Whether an earlier run may have posted notifications. Only the registration tells that none did.
    private nonisolated static func mayHavePosted(_ applicationID: String) -> Bool {
        isPackaged || ToastRegistration(applicationID: applicationID).exists
    }

    /// Runs `remove` if the application may have ever posted a notification, and logs its error.
    private nonisolated static func removeToasts(
        of applicationID: String,
        _ remove: @escaping @Sendable () -> WLResult
    ) async {
        guard mayHavePosted(applicationID) else {
            return
        }
        let result = await perform(remove)
        // `HRESULT_FROM_WIN32(ERROR_NOT_FOUND)` says that the notification is no longer there.
        if result < 0, result != Int32(bitPattern: 0x8007_0490) {
            SDLogger.swiftDuet.debug("A notification wasn't removed: \(WindowsError(result: result))")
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

    /// Registers the application in the registry, unless it's in a package, and listens for clicks, once per run.
    private func register(_ applicationID: String) throws(UserNotificationError) {
        guard !isRegistered else {
            return
        }
        let registration = ToastRegistration(applicationID: applicationID)
        do {
            if !Self.isPackaged {
                try registration.write()
            }
            try WindowsError.check(
                registration.activatorID.withUTF16Text { WLObserveToastClicks($0, toastWasClicked) }
            )
        }
        catch {
            throw .failed("the application can't be registered: \(error)")
        }
        isRegistered = true
    }
}

/// C callback invoked on the windows thread when the user clicks a toast or one of its buttons.
private func toastWasClicked(_ argument: UnsafePointer<UInt16>) {
    guard let response = Toast.response(from: String(utf16: argument)) else {
        SDLogger.swiftDuet.warning("A click on a notification brought an argument that SwiftDuet didn't write")
        return
    }
    onMainActor {
        ToastNotifier.handler.withLock { $0 }?(response)
    }
}

// MARK: - ToastRegistration

/// The registration of an application in `HKEY_CURRENT_USER\Software\Classes`, without which Windows shows no toasts
/// of an application outside a package: its name, and the COM class that receives the clicks, with the executable that
/// Windows starts for a click when the application isn't running.
struct ToastRegistration {
    /// The COM class's identifier, in braces.
    let activatorID: String
    /// The key with the application's name and COM class.
    let applicationKey: UserRegistryKey
    /// The key with the command that starts the application for a click.
    let commandKey: UserRegistryKey

    /// Creates the registration of the application `applicationID`, without writing it.
    init(applicationID: String) {
        activatorID = Toast.activatorID(applicationID: applicationID)
        applicationKey = UserRegistryKey(path: #"Software\Classes\AppUserModelId\"# + applicationID)
        commandKey = UserRegistryKey(path: #"Software\Classes\CLSID\"# + activatorID + #"\LocalServer32"#)
    }

    /// Whether the application has been registered, by this run or an earlier one.
    var exists: Bool {
        (try? applicationKey.values()["CustomActivator"]) == .string(activatorID)
    }

    /// Writes the registration, for the executable that runs.
    func write() throws(WindowsError) {
        try applicationKey.setValue(.string(PlatformApplication.name), named: "DisplayName")
        try applicationKey.setValue(.string(activatorID), named: "CustomActivator")
        if let executable = Bundle.main.executableURL?.windowsPath {
            try commandKey.setValue(.string("\"\(executable)\" \(Toast.launchOption)"), named: "")
        }
    }
}
