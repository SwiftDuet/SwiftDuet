import CGTK
import Foundation

// MARK: - Secrets + GTK

extension Secrets {
    /// Returns the Linux secret store backed by the freedesktop.org Secret Service API or, in a Flatpak, whose sandbox
    /// doesn't reach it, by a file that only the application can read.
    static func platformStore() -> any SecretStore {
        Sandbox.isFlatpak ? PortalSecretStore() : SecretServiceStore()
    }
}

// MARK: - SecretServiceStore

/// Linux ``SecretStore`` backed by the freedesktop.org Secret Service (`org.freedesktop.secrets`) on the D-Bus session
/// bus (provided by GNOME Keyring, KWallet, and compatible daemons) via GIO.
///
/// Secrets are stored in the default collection (typically the login keyring) with attributes `xdg:schema`
/// (``schema``),
/// `service`, and `key`, and labelled `<key> (<service>)` for display in tools such as Seahorse. Each operation opens
/// a `plain` transport session; the session bus is local to the user session and the Secret Service specification
/// itself does not rely on transport encryption against an active attacker. Locked items or collections are unlocked
/// before access, which may present a system unlock prompt that blocks the operation until answered.
///
/// Calls run synchronously on ``Secrets``'s serial queue (never on the GTK thread, which would freeze windows during an
/// unlock prompt), using a dedicated per-call `GMainContext` to receive prompt completion signals.
struct SecretServiceStore: SecretStore {
    /// `xdg:schema` attribute value identifying items managed by SwiftDuet.
    static let schema = "org.swiftduet.Secrets"

    /// Returns the stored secret for `service` and `key`, or `nil` if no matching item exists.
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

    /// Stores or replaces a secret in the default collection for `service` and `key`.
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

    /// Deletes all matching items for `service` and `key`, if any exist.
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

    /// Returns the `key` attributes of all items for `service` (readable even while locked).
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

    /// Lookup attribute dictionary identifying an item by `service` and `key`.
    private static func attributes(service: String, key: String) -> [String: String] {
        ["xdg:schema": schema, "service": service, "key": key]
    }
}

// MARK: - SecretServiceSession

/// Manages a single-operation Secret Service D-Bus session and wraps calls to `org.freedesktop.Secret.Service`,
/// `Collection`, `Item`, and `Prompt`.
///
/// Used exclusively on ``Secrets``'s queue for one operation, closing the session automatically on deallocation.
private final class SecretServiceSession {
    /// Well-known D-Bus name of the Secret Service.
    private static let service = "org.freedesktop.secrets"
    /// Object path of the root Secret Service object.
    private static let servicePath = "/org/freedesktop/secrets"

    /// Session D-Bus connection.
    private let bus: OpaquePointer
    /// Object path of the active Secret Service session.
    private var session = "/"

    /// Opens a `plain` session with the Secret Service.
    ///
    /// - Throws: ``SecretsError/unavailable(_:)`` with ``SecretsError/UnavailableReason/noSessionBus`` or
    ///   ``SecretsError/UnavailableReason/noSecretService`` if the session bus or Secret Service is unavailable.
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

    /// Closes the Secret Service session.
    deinit {
        if session != "/", let reply = try? call(session, "org.freedesktop.Secret.Session", "Close", nil) {
            g_variant_unref(reply)
        }
    }

    // MARK: Service

    /// Searches for items matching `attributes`, returning separate paths for unlocked and locked items.
    func search(_ attributes: [String: String]) throws(SecretsError) -> (unlocked: [String], locked: [String]) {
        let reply = try callService("SearchItems", DBusValue.tuple([DBusValue.stringDictionary(attributes)]))
        defer { g_variant_unref(reply) }
        return (DBusValue.strings(in: reply, at: 0), DBusValue.strings(in: reply, at: 1))
    }

    /// Unlocks the given items or collections, prompting the user if required by the keyring daemon.
    ///
    /// - Throws: ``SecretsError/denied`` if the user dismissed the unlock prompt.
    func unlock(_ objects: [String]) throws(SecretsError) {
        let reply = try callService("Unlock", DBusValue.tuple([DBusValue.objectPaths(objects)]))
        defer { g_variant_unref(reply) }
        try prompt(DBusValue.string(in: reply, at: 1))
    }

    /// Returns the object path of the default collection.
    ///
    /// - Throws: ``SecretsError/unavailable(_:)`` with ``SecretsError/UnavailableReason/noDefaultCollection`` if no
    /// default collection is configured.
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

    /// Creates an item in `collection`, replacing any existing item with the same attributes.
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

    /// Reads the decrypted secret payload of an unlocked item.
    func secret(of item: String) throws(SecretsError) -> Data {
        let reply = try call(
            item,
            "org.freedesktop.Secret.Item",
            "GetSecret",
            DBusValue.tuple([DBusValue.objectPath(session)])
        )
        defer { g_variant_unref(reply) }
        // Reply structure is ((oayays)); the secret bytes live in field 2.
        return DBusValue.child(of: reply, at: 0) { secret in
            DBusValue.child(of: secret, at: 2, DBusValue.bytes(in:))
        }
    }

    /// Reads an item's `Attributes` property (accessible without unlocking the item).
    func attributes(of item: String) throws(SecretsError) -> [String: String] {
        let reply = try call(
            item,
            DBus.propertiesInterface,
            "Get",
            DBusValue.tuple([DBusValue.string("org.freedesktop.Secret.Item"), DBusValue.string("Attributes")])
        )
        defer { g_variant_unref(reply) }
        // Unwrap the `(v)` reply whose variant contains an `a{ss}` dictionary.
        return DBusValue.child(of: reply, at: 0) { boxed in
            let dictionary = g_variant_get_variant(boxed)!
            defer { g_variant_unref(dictionary) }
            return DBusValue.stringDictionary(in: dictionary)
        }
    }

    /// Deletes an unlocked item, prompting the user if required.
    func delete(_ item: String) throws(SecretsError) {
        let reply = try call(item, "org.freedesktop.Secret.Item", "Delete", nil)
        defer { g_variant_unref(reply) }
        try prompt(DBusValue.string(in: reply, at: 0))
    }

    /// Encodes a Secret Service `(oayays)` secret struct for the active session.
    private func secret(_ value: Data, contentType: String) -> OpaquePointer {
        DBusValue.tuple([
            DBusValue.objectPath(session),
            DBusValue.bytes(Data()),
            DBusValue.bytes(value),
            DBusValue.string(contentType),
        ])
    }

    // MARK: Prompts

    /// Presents an unlock/confirmation prompt when needed and blocks until the user completes or dismisses it.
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
            DBus.busName,
            DBus.busName,
            "NameOwnerChanged",
            DBus.busPath,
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

    /// Invokes a method on the root `org.freedesktop.Secret.Service` object.
    private func callService(_ method: String, _ parameters: OpaquePointer?) throws(SecretsError) -> OpaquePointer {
        try call(Self.servicePath, "org.freedesktop.Secret.Service", method, parameters)
    }

    /// Synchronously invokes a D-Bus method on the Secret Service (auto-starting it if necessary) using GIO's default
    /// timeout.
    ///
    /// - Parameters:
    ///   - path: Target D-Bus object path.
    ///   - interface: Target D-Bus interface name.
    ///   - method: Method name to invoke.
    ///   - parameters: Floating tuple of arguments (consumed by the call), or `nil` for none.
    /// - Returns: Retained reply tuple; the caller must release it with `g_variant_unref`.
    /// - Throws: ``SecretsError/unavailable(_:)`` with ``SecretsError/UnavailableReason/noSecretService`` if the
    /// service is not available, or ``SecretsError/failed(_:)`` for other D-Bus errors.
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

/// Completion state populated by a prompt's `Completed` signal handler.
private final class PromptOutcome {
    /// Whether the prompt has completed.
    var isCompleted = false
    /// Whether the user dismissed the prompt.
    var isDismissed = false
    /// Whether the service's name changed owner, as it does when the service ends or starts again, which ends the
    /// prompt without its signal.
    var hasLostService = false
}

/// `GDBusSignalCallback` for a prompt's `Completed(b dismissed, v result)` signal; `data` is an unretained
/// ``PromptOutcome`` kept alive by the caller.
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
