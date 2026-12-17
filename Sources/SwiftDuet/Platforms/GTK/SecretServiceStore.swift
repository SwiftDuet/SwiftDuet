import CGTK
import Foundation

// MARK: - Secrets + GTK

extension Secrets {
    /// The store of the secrets on Linux: the Secret Service.
    static func platformStore() -> any SecretStore {
        SecretServiceStore()
    }
}

// MARK: - SecretServiceStore

/// The store of the secrets on Linux: the Secret Service, `org.freedesktop.secrets` on the session bus, which GNOME
/// Keyring and KWallet provide, reached with GIO's D-Bus.
///
/// Each secret is an item of the default collection, usually the login keyring, with the attributes `xdg:schema`,
/// always ``schema``, `service` and `key`, and the label `<key> (<service>)`, which Seahorse shows. Each call opens a
/// session of its own with the `plain` algorithm, whose secrets cross the session bus unencrypted: the bus is the
/// user's, and the specification itself doesn't expect its encryption to stop an active attack. Locked items and
/// collections are unlocked first, which may make the service ask the user, through a prompt whose answer the call
/// waits for.
///
/// The calls are GIO's synchronous ones, made on the queue of ``Secrets``, not on GTK's thread, whose windows would
/// stop responding while the user answers a prompt; GIO's D-Bus can be used from any thread. A prompt's signal is
/// received in a main context of the call's own.
struct SecretServiceStore: SecretStore {
    /// The value of the `xdg:schema` attribute of every item that SwiftDuet keeps.
    static let schema = "org.swiftduet.Secrets"

    /// Returns the secret of the item of a service and a key, or `nil` if there's none.
    func read(service: String, key: String) throws(SecretsError) -> Data? {
        let session = try SecretServiceSession()
        let (unlocked, locked) = try session.search(Self.attributes(service: service, key: key))
        guard let item = unlocked.first ?? locked.first else {
            return nil
        }
        if unlocked.isEmpty {
            try session.unlock([item])
        }
        return try session.secret(of: item)
    }

    /// Writes the item of a service and a key in the default collection, in place of the one that was there.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        let session = try SecretServiceSession()
        let collection = try session.defaultCollection()
        try session.unlock([collection])
        try session.createItem(
            in: collection,
            label: "\(key) (\(service))",
            attributes: Self.attributes(service: service, key: key),
            secret: value,
            contentType: contentType
        )
    }

    /// Removes every item of a service and a key, if there's one.
    func delete(service: String, key: String) throws(SecretsError) {
        let session = try SecretServiceSession()
        let (unlocked, locked) = try session.search(Self.attributes(service: service, key: key))
        if !locked.isEmpty {
            try session.unlock(locked)
        }
        for item in unlocked + locked {
            try session.delete(item)
        }
    }

    /// Returns the `key` attributes of the items of a service, which can be read while they're locked.
    func keys(service: String) throws(SecretsError) -> [String] {
        let session = try SecretServiceSession()
        let (unlocked, locked) = try session.search(["xdg:schema": Self.schema, "service": service])
        var keys: [String] = []
        for item in unlocked + locked {
            if let key = try session.attributes(of: item)["key"] {
                keys.append(key)
            }
        }
        return keys
    }

    /// The attributes of the item of a service and a key.
    private static func attributes(service: String, key: String) -> [String: String] {
        ["xdg:schema": schema, "service": service, "key": key]
    }
}

// MARK: - SecretServiceSession

/// A session with the Secret Service, open while it lives, and the calls of the service's interfaces:
/// `org.freedesktop.Secret.Service`, `Collection`, `Item` and `Prompt`.
///
/// It's used on one thread, the queue of ``Secrets``, for one call, and closes the session when it's released.
private final class SecretServiceSession {
    /// The well-known name of the Secret Service on the session bus.
    private static let service = "org.freedesktop.secrets"
    /// The path of the service's object.
    private static let servicePath = "/org/freedesktop/secrets"

    /// The connection to the session bus.
    private let bus: OpaquePointer
    /// The path of the session, in which the secrets are read and written.
    private var session = "/"

    /// Opens a session with the `plain` algorithm.
    ///
    /// - Throws: ``SecretsError/unavailable(_:)``, ``SecretsError/UnavailableReason/noSessionBus`` or
    ///   ``SecretsError/UnavailableReason/noSecretService``, if there's no session bus or no Secret Service on it.
    init() throws(SecretsError) {
        guard let bus = DBus.sessionBus else {
            throw .unavailable(.noSessionBus)
        }
        self.bus = bus
        let reply = try callService(
            "OpenSession",
            DBusValue.tuple([DBusValue.string("plain"), DBusValue.variant(DBusValue.string(""))])
        )
        defer { g_variant_unref(reply) }
        session = DBusValue.string(in: reply, at: 1)
    }

    /// Closes the session.
    deinit {
        if session != "/", let reply = try? call(session, "org.freedesktop.Secret.Session", "Close", nil) {
            g_variant_unref(reply)
        }
    }

    // MARK: Service

    /// The paths of the items whose attributes include those given, unlocked and locked.
    func search(_ attributes: [String: String]) throws(SecretsError) -> (unlocked: [String], locked: [String]) {
        let reply = try callService("SearchItems", DBusValue.tuple([DBusValue.stringDictionary(attributes)]))
        defer { g_variant_unref(reply) }
        return (DBusValue.strings(in: reply, at: 0), DBusValue.strings(in: reply, at: 1))
    }

    /// Unlocks items or collections, asking the user if the service needs to.
    ///
    /// - Throws: ``SecretsError/denied`` if the user dismissed the prompt.
    func unlock(_ objects: [String]) throws(SecretsError) {
        let reply = try callService("Unlock", DBusValue.tuple([DBusValue.objectPaths(objects)]))
        defer { g_variant_unref(reply) }
        try prompt(DBusValue.string(in: reply, at: 1))
    }

    /// The path of the default collection.
    ///
    /// - Throws: ``SecretsError/unavailable(_:)``, ``SecretsError/UnavailableReason/noDefaultCollection``, if the
    /// service has no default collection.
    func defaultCollection() throws(SecretsError) -> String {
        let reply = try callService("ReadAlias", DBusValue.tuple([DBusValue.string("default")]))
        defer { g_variant_unref(reply) }
        let collection = DBusValue.string(in: reply, at: 0)
        guard collection != "/" else {
            throw .unavailable(.noDefaultCollection)
        }
        return collection
    }

    // MARK: Collection and items

    /// Creates an item in a collection, or replaces the one with the same attributes.
    func createItem(
        in collection: String,
        label: String,
        attributes: [String: String],
        secret: Data,
        contentType: String
    ) throws(SecretsError) {
        let properties = DBusValue.dictionary([
            ("org.freedesktop.Secret.Item.Label", DBusValue.string(label)),
            ("org.freedesktop.Secret.Item.Attributes", DBusValue.stringDictionary(attributes)),
        ])
        let reply = try call(
            collection,
            "org.freedesktop.Secret.Collection",
            "CreateItem",
            DBusValue.tuple([properties, self.secret(secret, contentType: contentType), DBusValue.bool(true)])
        )
        defer { g_variant_unref(reply) }
        try prompt(DBusValue.string(in: reply, at: 1))
    }

    /// The secret of an unlocked item, in the session.
    func secret(of item: String) throws(SecretsError) -> Data {
        let reply = try call(
            item,
            "org.freedesktop.Secret.Item",
            "GetSecret",
            DBusValue.tuple([DBusValue.objectPath(session)])
        )
        defer { g_variant_unref(reply) }
        // ((oayays)): the secret's value is the third field of the structure.
        return DBusValue.child(of: reply, at: 0) { secret in
            DBusValue.child(of: secret, at: 2, DBusValue.bytes(in:))
        }
    }

    /// The attributes of an item, which can be read even while it's locked.
    func attributes(of item: String) throws(SecretsError) -> [String: String] {
        let reply = try call(
            item,
            "org.freedesktop.DBus.Properties",
            "Get",
            DBusValue.tuple([DBusValue.string("org.freedesktop.Secret.Item"), DBusValue.string("Attributes")])
        )
        defer { g_variant_unref(reply) }
        // (v), whose variant holds an a{ss}.
        return DBusValue.child(of: reply, at: 0) { boxed in
            let dictionary = g_variant_get_variant(boxed)!
            defer { g_variant_unref(dictionary) }
            return DBusValue.stringDictionary(in: dictionary)
        }
    }

    /// Deletes an unlocked item, asking the user if the service needs to.
    func delete(_ item: String) throws(SecretsError) {
        let reply = try call(item, "org.freedesktop.Secret.Item", "Delete", nil)
        defer { g_variant_unref(reply) }
        try prompt(DBusValue.string(in: reply, at: 0))
    }

    /// The structure of a secret in the session, `(oayays)`.
    private func secret(_ value: Data, contentType: String) -> OpaquePointer {
        DBusValue.tuple([
            DBusValue.objectPath(session),
            DBusValue.bytes(Data()),
            DBusValue.bytes(value),
            DBusValue.string(contentType),
        ])
    }

    // MARK: Prompts

    /// Shows a prompt, if there's one, and waits for the user to complete or dismiss it.
    ///
    /// The `Completed` signal is received in a main context of the call's own, the thread's default while it waits, so
    /// that GIO calls its handler here, on this thread, and nothing else runs meanwhile. Only the service's signal
    /// counts, not one that another client of the bus sends. The wait ends too if the service leaves the bus, or the
    /// bus closes, which a source that wakes the context every second notices.
    ///
    /// - Parameter prompt: The prompt's path, or `/` for none.
    /// - Throws: ``SecretsError/denied`` if the user dismissed it, or the service couldn't show it, and
    /// ``SecretsError/failed(_:)`` if the service left the bus, or the bus closed, before it completed.
    private func prompt(_ prompt: String) throws(SecretsError) {
        guard prompt != "/" else {
            return
        }
        let context = g_main_context_new()
        g_main_context_push_thread_default(context)
        defer {
            g_main_context_pop_thread_default(context)
            g_main_context_unref(context)
        }
        let outcome = PromptOutcome()
        let subscription = g_dbus_connection_signal_subscribe(
            bus,
            Self.service,
            "org.freedesktop.Secret.Prompt",
            "Completed",
            prompt,
            nil,
            CGTKDBusSignalNone,
            promptCompleted,
            Unmanaged.passUnretained(outcome).toOpaque(),
            nil
        )
        defer { g_dbus_connection_signal_unsubscribe(bus, subscription) }
        let ownerSubscription = g_dbus_connection_signal_subscribe(
            bus,
            "org.freedesktop.DBus",
            "org.freedesktop.DBus",
            "NameOwnerChanged",
            "/org/freedesktop/DBus",
            Self.service,
            CGTKDBusSignalNone,
            promptServiceChangedOwner,
            Unmanaged.passUnretained(outcome).toOpaque(),
            nil
        )
        defer { g_dbus_connection_signal_unsubscribe(bus, ownerSubscription) }
        let wake = g_timeout_source_new_seconds(1)
        g_source_set_callback(wake, wakePromptWait, nil, nil)
        g_source_attach(wake, context)
        defer {
            g_source_destroy(wake)
            g_source_unref(wake)
        }
        // The window's identifier is empty: the application doesn't give the service one of its windows.
        let reply = try call(prompt, "org.freedesktop.Secret.Prompt", "Prompt", DBusValue.tuple([DBusValue.string("")]))
        g_variant_unref(reply)
        while !outcome.isCompleted, !outcome.hasLostService, g_dbus_connection_is_closed(bus) == 0 {
            g_main_context_iteration(context, 1)
        }
        guard outcome.isCompleted else {
            throw .failed("the Secret Service left the bus, or the bus closed, before the user answered its prompt")
        }
        if outcome.isDismissed {
            throw .denied
        }
    }

    // MARK: Calls

    /// Calls a method of the service's object, and returns its answer.
    private func callService(_ method: String, _ parameters: OpaquePointer?) throws(SecretsError) -> OpaquePointer {
        try call(Self.servicePath, "org.freedesktop.Secret.Service", method, parameters)
    }

    /// Calls a method of an object of the Secret Service, waiting for its answer as long as GIO's default allows, and
    /// starting the service if it isn't running and the bus can.
    ///
    /// - Parameters:
    ///   - path: The object's path.
    ///   - interface: The method's interface.
    ///   - method: The method's name.
    ///   - parameters: The parameters, a tuple, or `nil` for none, which the call takes.
    /// - Returns: The answer, a tuple, with a reference that the caller releases.
    /// - Throws: ``SecretsError/unavailable(_:)``, ``SecretsError/UnavailableReason/noSecretService``, if there's no
    /// Secret Service on the bus, and ``SecretsError/failed(_:)`` with the D-Bus error otherwise.
    private func call(
        _ path: String,
        _ interface: String,
        _ method: String,
        _ parameters: OpaquePointer?
    ) throws(SecretsError) -> OpaquePointer {
        var error: UnsafeMutablePointer<GError>?
        let reply = g_dbus_connection_call_sync(
            bus,
            Self.service,
            path,
            interface,
            method,
            parameters,
            nil,
            CGTKDBusCallNone,
            -1,
            nil,
            &error
        )
        if let reply {
            return reply
        }
        let name = error.flatMap { g_dbus_error_get_remote_error($0) }.map { remote in
            defer { g_free(remote) }
            return String(cString: remote)
        }
        let message = takeMessage(of: error) ?? "unknown error"
        switch name {
        case "org.freedesktop.DBus.Error.ServiceUnknown", "org.freedesktop.DBus.Error.NameHasNoOwner":
            throw .unavailable(.noSecretService)
        default:
            throw .failed("\(interface).\(method) failed: \(message)")
        }
    }
}

// MARK: - Prompt

/// The outcome of a prompt, which the handler of its `Completed` signal fills in.
private final class PromptOutcome {
    /// Whether the prompt has completed.
    var isCompleted = false
    /// Whether the user dismissed it.
    var isDismissed = false
    /// Whether the service's name changed owner, as it does when the service ends or starts again, which ends the
    /// prompt without its signal.
    var hasLostService = false
}

/// The `GDBusSignalCallback` of a prompt's `Completed (b dismissed, v result)` signal, whose data is the
/// ``PromptOutcome`` that the waiting call keeps alive.
private func promptCompleted(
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
    let outcome = Unmanaged<PromptOutcome>.fromOpaque(data).takeUnretainedValue()
    outcome.isDismissed = DBusValue.child(of: parameters, at: 0) { g_variant_get_boolean($0) != 0 }
    outcome.isCompleted = true
}

/// The `GDBusSignalCallback` of the bus's `NameOwnerChanged` signal for the Secret Service's name, whose data is the
/// ``PromptOutcome`` that the waiting call keeps alive.
private func promptServiceChangedOwner(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ signal: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ data: gpointer?
) {
    guard let data else {
        return
    }
    Unmanaged<PromptOutcome>.fromOpaque(data).takeUnretainedValue().hasLostService = true
}

/// The `GSourceFunc` that wakes the wait for a prompt every second, so that it notices a bus that closed.
private func wakePromptWait(_ data: gpointer?) -> gboolean {
    1
}
