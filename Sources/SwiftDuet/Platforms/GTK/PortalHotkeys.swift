import CGTK
import Foundation
import Synchronization

// MARK: - GlobalHotkeys + GTK

extension GlobalHotkeys {
    /// The hotkeys of Linux.
    static func platformBackend() -> any GlobalHotkeyBackend {
        PortalHotkeys()
    }
}

// MARK: - PortalHotkeys

/// Registers global hotkeys with the desktop's portal, `org.freedesktop.portal.GlobalShortcuts`, in a Flatpak or
/// outside one.
///
/// The portal takes the shortcuts of a session all at once and only once, so each list of hotkeys has a session of its
/// own. The desktop usually shows them to the user, who chooses the keys, and answers when the user does.
final class PortalHotkeys: GlobalHotkeyBackend {
    /// The portal's interface.
    nonisolated static let interface = "org.freedesktop.portal.GlobalShortcuts"
    /// The interface of a session, which has a method to close it.
    private nonisolated static let sessionInterface = "org.freedesktop.portal.Session"
    /// Queue of the calls to the portal, which wait for its answer.
    private nonisolated static let queue = DispatchQueue(label: "org.swiftduet.PortalHotkeys")

    /// Receives the number of each hotkey pressed.
    private var press: (@MainActor @Sendable (MenuItemID) -> Void)?
    /// Receives each hotkey that couldn't be registered.
    private var fail: (@MainActor @Sendable (MenuItemID, HotkeyError) -> Void)?
    /// The hotkeys to have registered.
    private var hotkeys: [ResolvedHotkey] = []
    /// How many times the hotkeys were replaced, so that a registration knows when another follows it.
    private var generation = 0
    /// The registration in course, or the last one.
    private var registration: Task<Void, Never>?
    /// The request that waits for the desktop's answer, or `nil`.
    private var request: PortalRequest?
    /// The connection to the bus that the portal knows the application by, once it's needed.
    private var connection: PortalConnection?
    /// The object path of the session with the hotkeys, or `nil` while there's none.
    private var session: String?
    /// Relays the presses from the GTK thread.
    private let relay = EventRelay<PortalPress>()

    /// Keeps `press` and `fail`; the portal is called only when there are hotkeys.
    func start(
        press: @escaping @MainActor @Sendable (MenuItemID) -> Void,
        fail: @escaping @MainActor @Sendable (MenuItemID, HotkeyError) -> Void
    ) {
        self.press = press
        self.fail = fail
        relay.handle = { [weak self] in self?.pressed($0) }
    }

    /// Registers `hotkeys` in place of those registered before, once the registration in course, if any, stops.
    func register(_ hotkeys: [ResolvedHotkey]) {
        self.hotkeys = hotkeys
        generation += 1
        request?.finish(with: .abandoned)
        registration = Task { [previous = registration, generation] in
            await previous?.value
            await replaceSession(generation: generation)
        }
    }

    /// Passes on a press, unless it's of a session that another replaced.
    private func pressed(_ event: PortalPress) {
        guard event.session == session, let hotkey = hotkeys.first(where: { $0.id == event.id }) else {
            return
        }
        press?(hotkey.number)
    }

    // MARK: Registering

    /// Closes the session, and opens another with the hotkeys, if there are any and no others followed them.
    private func replaceSession(generation: Int) async {
        guard generation == self.generation else {
            return
        }
        if let session, let connection {
            self.session = nil
            await Self.perform { connection.close(session, interface: Self.sessionInterface) }
        }
        guard generation == self.generation, !hotkeys.isEmpty else {
            return
        }
        if let error = await openSession(generation: generation), generation == self.generation {
            for hotkey in hotkeys {
                fail?(hotkey.number, error)
            }
        }
    }

    /// Opens a session with the hotkeys, and tells which ones the desktop left out.
    ///
    /// - Returns: Why none of them works, or `nil` if the desktop answered for each, or if others replaced them
    ///   meanwhile.
    private func openSession(generation: Int) async -> HotkeyError? {
        guard DBus.sessionBus != nil else {
            return .unavailable
        }
        switch await Self.perform({ DesktopPortal.support(for: Self.interface) }) {
        case .version: break
        case .missing: return .unavailable
        case let .failed(message): return .failed("the portal didn't answer: \(message)")
        }
        if connection == nil {
            let applicationID = Desktop.shared.applicationID.flatMap { ApplicationIdentifier.isValid($0) ? $0 : nil }
            let sink = relay.sink()
            connection = await Self.perform { PortalConnection(applicationID: applicationID, press: sink) }
        }
        guard let connection else {
            return .unavailable
        }

        let creation = await answer(from: connection, to: "CreateSession", generation: generation) { token in
            DBusValue.tuple([DBusValue.dictionary([
                ("handle_token", DBusValue.string(token)),
                ("session_handle_token", DBusValue.string(token)),
            ])])
        }
        let session: String
        switch creation {
        case let .success(results):
            guard let path = results.session else {
                return .failed("the portal gave no session")
            }
            session = path
        case .cancelled: return .denied
        case let .failed(message): return .failed(message)
        case .abandoned: return nil
        }

        let list = hotkeys.map { PortalShortcut(id: $0.id, description: $0.description, shortcut: $0.shortcut) }
        let binding = await answer(from: connection, to: "BindShortcuts", generation: generation) { token in
            DBusValue.tuple([
                DBusValue.objectPath(session),
                PortalShortcut.value(of: list),
                DBusValue.string(""),
                DBusValue.dictionary([("handle_token", DBusValue.string(token))]),
            ])
        }
        if case let .success(results) = binding, generation == self.generation {
            self.session = session
            for hotkey in hotkeys where !results.shortcuts.contains(hotkey.id) {
                fail?(hotkey.number, .denied)
            }
            return nil
        }
        await Self.perform { connection.close(session, interface: Self.sessionInterface) }
        return switch binding {
        case .success, .abandoned: nil
        case .cancelled: .denied
        case let .failed(message): .failed(message)
        }
    }

    /// Calls `method` of the portal and waits for the desktop's answer, which may take as long as the user does.
    ///
    /// - Parameters:
    ///   - connection: The connection to the bus.
    ///   - method: A method that answers with a request.
    ///   - generation: The registration that asks, which stops waiting when another follows it.
    ///   - parameters: Returns the method's arguments, given the request's token.
    private func answer(
        from connection: PortalConnection,
        to method: String,
        generation: Int,
        parameters: @escaping @Sendable (String) -> OpaquePointer
    ) async -> PortalAnswer {
        guard generation == self.generation else {
            return .abandoned
        }
        let token = "swiftduet\(UInt64.random(in: 0 ... .max))"
        let request = PortalRequest(path: connection.requestPath(token: token))
        self.request = request
        // Before the call, whose answer may come first.
        let subscription = connection.listen(to: request)
        await Self.perform {
            let call = DesktopPortal.call(method, of: Self.interface, parameters(token), on: connection.bus)
            if let reply = call.reply {
                g_variant_unref(reply)
            }
            else {
                // GNOME's needs to know the application, whose connection couldn't register its identifier.
                let advice = call.errorName == "org.freedesktop.portal.Error.NotAllowed" && !Sandbox.isFlatpak
                    ? "; Desktop.shared.applicationID must be the name of an installed .desktop file" : ""
                request.finish(with: .failed("the portal refused \(method): \(call.message)\(advice)"))
            }
        }
        let answer = await request.answer()
        self.request = nil
        connection.stopListening(subscription)
        if case .abandoned = answer {
            // Takes away what the desktop may be showing.
            await Self.perform { connection.close(request.path, interface: PortalConnection.requestInterface) }
        }
        return answer
    }

    /// Runs `work` on ``queue``, without holding the main actor.
    private nonisolated static func perform<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }
}

// MARK: - PortalShortcut

/// A hotkey as the portal takes it.
struct PortalShortcut: Sendable {
    /// The hotkey's identifier.
    let id: String
    /// What the hotkey does, for the user.
    let description: String
    /// The keys that the application suggests.
    let shortcut: KeyboardShortcut

    /// The value of `shortcuts` as `BindShortcuts` takes them, `a(sa{sv})`.
    static func value(of shortcuts: [PortalShortcut]) -> OpaquePointer {
        DBusValue.array(of: "(sa{sv})", shortcuts.map { shortcut in
            var values = [("description", DBusValue.string(shortcut.description))]
            if let trigger = shortcut.trigger {
                values.append(("preferred_trigger", DBusValue.string(trigger)))
            }
            return DBusValue.tuple([DBusValue.string(shortcut.id), DBusValue.dictionary(values)])
        })
    }

    /// The keys as freedesktop.org's shortcuts specification writes them, such as `CTRL+SHIFT+v`, or `nil` if GDK has
    /// no name for the key.
    var trigger: String? {
        let key = GTKMenuItem.Shortcut(shortcut)
        guard let name = gdk_keyval_name(key.keyval) else {
            return nil
        }
        var parts: [String] = []
        if key.modifiers & GDK_CONTROL_MASK.rawValue != 0 {
            parts.append("CTRL")
        }
        if key.modifiers & GDK_ALT_MASK.rawValue != 0 {
            parts.append("ALT")
        }
        if key.modifiers & GDK_SHIFT_MASK.rawValue != 0 {
            parts.append("SHIFT")
        }
        return (parts + [String(cString: name)]).joined(separator: "+")
    }
}

// MARK: - PortalPress

/// A press of a global hotkey, as the portal's `Activated` tells it.
struct PortalPress: Equatable {
    /// The object path of the session.
    let session: String
    /// The hotkey's identifier.
    let id: String
    /// The XDG activation token with which a window can take the focus, or `nil` if the portal gave none.
    let activationToken: String?

    /// Reads the arguments of `Activated`, `(osta{sv})`, or returns `nil` if they're others.
    init?(_ parameters: OpaquePointer) {
        guard String(cString: g_variant_get_type_string(parameters)) == "(osta{sv})" else {
            return nil
        }
        session = DBusValue.string(in: parameters, at: 0)
        id = DBusValue.string(in: parameters, at: 1)
        activationToken = DBusValue
            .child(of: parameters, at: 3) { DBusValue.string(forKey: "activation_token", in: $0) }
    }
}

// MARK: - PortalAnswer

/// How a request to the portal ended.
enum PortalAnswer: Equatable {
    /// What ``PortalHotkeys`` needs of the results of a request that succeeded.
    struct Results: Equatable {
        /// The object path of the session created, or `nil` if the request creates none.
        var session: String?
        /// The identifiers of the shortcuts that the desktop took.
        var shortcuts: [String] = []
    }

    /// The desktop did it.
    case success(Results)
    /// The user dismissed what the desktop asked.
    case cancelled
    /// The portal refused it, or it ended in another way.
    case failed(String)
    /// The application no longer wants the answer.
    case abandoned

    /// Reads the arguments of a request's `Response`, `(ua{sv})`.
    init(_ parameters: OpaquePointer) {
        guard String(cString: g_variant_get_type_string(parameters)) == "(ua{sv})" else {
            self = .failed("the portal's answer isn't one")
            return
        }
        switch DBusValue.uint32(in: parameters, at: 0) {
        case 0:
            self = DBusValue.child(of: parameters, at: 1) { results in
                .success(Results(
                    session: DBusValue.string(forKey: "session_handle", in: results),
                    shortcuts: Self.shortcuts(in: results)
                ))
            }
        case 1: self = .cancelled
        default: self = .failed("the desktop didn't do what the portal asked")
        }
    }

    /// The identifiers under `shortcuts`, an `a(sa{sv})`, in `results`.
    private static func shortcuts(in results: OpaquePointer) -> [String] {
        guard let list = g_variant_lookup_value(results, "shortcuts", nil) else {
            return []
        }
        defer { g_variant_unref(list) }
        guard String(cString: g_variant_get_type_string(list)) == "a(sa{sv})" else {
            return []
        }
        return (0 ..< DBusValue.count(of: list)).map { index in
            DBusValue.child(of: list, at: index) { DBusValue.string(in: $0, at: 0) }
        }
    }
}

// MARK: - PortalRequest

/// A request to the portal, whose answer comes in a signal. Safe to use from any thread.
final class PortalRequest: Sendable {
    /// The answer, once there's one, and what waits for it.
    private struct State {
        var answer: PortalAnswer?
        var continuation: CheckedContinuation<PortalAnswer, Never>?
    }

    /// The request's object path.
    let path: String
    /// Guards the answer, which can come from any thread.
    private let state = Mutex(State())

    /// Creates a request with the object path that the portal will give it.
    init(path: String) {
        self.path = path
    }

    /// Records the answer, unless there's one already.
    func finish(with answer: PortalAnswer) {
        let continuation = state.withLock { state -> CheckedContinuation<PortalAnswer, Never>? in
            guard state.answer == nil else {
                return nil
            }
            state.answer = answer
            return state.continuation.take()
        }
        continuation?.resume(returning: answer)
    }

    /// Waits for the answer. Called once.
    func answer() async -> PortalAnswer {
        await withCheckedContinuation { continuation in
            let answer = state.withLock { state -> PortalAnswer? in
                if state.answer == nil {
                    state.continuation = continuation
                }
                return state.answer
            }
            if let answer {
                continuation.resume(returning: answer)
            }
        }
    }
}

// MARK: - PortalConnection

/// A connection to the session bus only for the hotkeys, which stays open until the process exits.
///
/// Outside a Flatpak, the portal knows an application by its connection, once it registers its identifier, which it has
/// to do before any other call. GTK calls the portal in the shared connection as it starts.
final class PortalConnection: @unchecked Sendable {
    /// The interface of a request, which has its answer and a method to close it.
    static let requestInterface = "org.freedesktop.portal.Request"

    /// GLib's connection, which is thread-safe.
    let bus: OpaquePointer
    /// The connection's name on the bus, as the portal writes it in object paths.
    private let sender: String

    /// Opens the connection, registers `applicationID`, outside a Flatpak, and listens to the presses, or returns `nil`
    /// if the bus can't be reached.
    ///
    /// - Parameters:
    ///   - applicationID: The application's identifier, or `nil` if it has no valid one.
    ///   - press: Receives the presses, on the GTK thread.
    init?(applicationID: String?, press: @escaping @Sendable (PortalPress) -> Void) {
        var error: UnsafeMutablePointer<GError>?
        guard let address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, nil, &error) else {
            SDLogger.swiftDuet.warning("The session's D-Bus can't be found: \(takeMessage(of: error) ?? "")")
            return nil
        }
        defer { g_free(address) }
        guard let bus = g_dbus_connection_new_for_address_sync(address, CGTKDBusMessageBusClient, nil, nil, &error),
              let name = g_dbus_connection_get_unique_name(bus) else {
            SDLogger.swiftDuet.warning("The session's D-Bus can't be reached: \(takeMessage(of: error) ?? "")")
            return nil
        }
        g_dbus_connection_set_exit_on_close(bus, 0)
        self.bus = bus
        sender = Self.sender(named: String(cString: name))
        if let applicationID, !Sandbox.isFlatpak {
            let call = DesktopPortal.call(
                "Register",
                of: "org.freedesktop.host.portal.Registry",
                DBusValue.tuple([DBusValue.string(applicationID), DBusValue.dictionary([])]),
                on: bus
            )
            if let reply = call.reply {
                g_variant_unref(reply)
            }
            else {
                // Older portals don't have it, and the desktop may not need it.
                SDLogger.swiftDuet.debug("The desktop's portal doesn't know the application: \(call.message)")
            }
        }
        let sink = PortalPressSink(press)
        GTKThread.sync { [self] in
            _ = g_dbus_connection_signal_subscribe(
                self.bus,
                DesktopPortal.service,
                PortalHotkeys.interface,
                "Activated",
                DesktopPortal.path,
                nil,
                CGTKDBusSignalNone,
                portalDidActivateShortcut,
                Unmanaged.passRetained(sink).toOpaque(),
                nil
            )
        }
    }

    /// A connection's unique name, such as `:1.42`, as the portal writes it in object paths, `1_42`.
    static func sender(named name: String) -> String {
        name.drop { $0 == ":" }.replacingOccurrences(of: ".", with: "_")
    }

    /// The object path that the portal gives to the request of a call with `token`.
    func requestPath(token: String) -> String {
        "\(DesktopPortal.path)/request/\(sender)/\(token)"
    }

    /// Gives `request` the answer that comes in its `Response`, until ``stopListening(_:)`` is given the result.
    func listen(to request: PortalRequest) -> guint {
        GTKThread.sync { [self] in
            g_dbus_connection_signal_subscribe(
                bus,
                DesktopPortal.service,
                Self.requestInterface,
                "Response",
                request.path,
                nil,
                CGTKDBusSignalNone,
                portalDidRespond,
                Unmanaged.passRetained(request).toOpaque(),
                releasePortalRequest
            )
        }
    }

    /// Ends a subscription of ``listen(to:)``.
    func stopListening(_ subscription: guint) {
        GTKThread.post { [self] in
            g_dbus_connection_signal_unsubscribe(bus, subscription)
        }
    }

    /// Closes the session or the request at `path`, which may have ended already.
    func close(_ path: String, interface: String) {
        let call = DesktopPortal.call("Close", of: interface, DBusValue.tuple([]), at: path, on: bus)
        if let reply = call.reply {
            g_variant_unref(reply)
        }
    }
}

// MARK: - Signals

/// Holds what receives the presses, for as long as the process runs.
private final class PortalPressSink: Sendable {
    /// Receives each press.
    let send: @Sendable (PortalPress) -> Void

    /// Wraps `send`.
    init(_ send: @escaping @Sendable (PortalPress) -> Void) {
        self.send = send
    }
}

/// The `GDBusSignalCallback` of the portal's `Activated`, whose data is the retained ``PortalPressSink``.
private func portalDidActivateShortcut(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ signal: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ data: gpointer?
) {
    guard let parameters, let data, let press = PortalPress(parameters) else {
        return
    }
    if let token = press.activationToken {
        // The next window to be activated takes the focus with it, as after a click on a notification.
        NotificationServer.activationToken = token
    }
    Unmanaged<PortalPressSink>.fromOpaque(data).takeUnretainedValue().send(press)
}

/// The `GDBusSignalCallback` of a request's `Response`, whose data is the retained ``PortalRequest``.
private func portalDidRespond(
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
    Unmanaged<PortalRequest>.fromOpaque(data).takeUnretainedValue().finish(with: PortalAnswer(parameters))
}

/// The `GDestroyNotify` that releases a request once its subscription ends.
private func releasePortalRequest(_ data: gpointer?) {
    if let data {
        Unmanaged<PortalRequest>.fromOpaque(data).release()
    }
}
