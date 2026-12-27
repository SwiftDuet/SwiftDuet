import CGTK
import Foundation

// MARK: - PortalSecretStore

/// The ``SecretStore`` of an application in a Flatpak: an encrypted file in the application's own data directory, whose
/// key the desktop's portal gives only to this application.
///
/// The desktop's Secret Service would give each application the secrets of all the others, so a sandbox doesn't reach
/// it. The portal, `org.freedesktop.portal.Secret`, gives instead a key, which the desktop keeps in the user's keyring,
/// and `libsecret` keeps the secrets with it as it does for GNOME's applications, in `keyrings/default.keyring`.
///
/// Calls run synchronously on ``Secrets``'s serial queue, since the desktop may ask the user to unlock the keyring.
struct PortalSecretStore: SecretStore {
    /// The portal's interface.
    static let interface = "org.freedesktop.portal.Secret"

    /// Makes `libsecret` keep the secrets in the file, whatever the version of the portal: by itself, it does so only
    /// with the first, and else looks for the Secret Service.
    ///
    /// It must be called before the process has other threads, since it changes the environment. WebKitGTK uses
    /// `libsecret` too, for the passwords of pages.
    static func prepareEnvironment() {
        setenv("SECRET_BACKEND", "file", 0)
    }

    /// Returns the stored secret for `service` and `key`, or `nil` if there's none.
    func read(service: String, key: String) throws(SecretsError) -> Data? {
        let library = try Self.library()
        return try library.withAttributes(["service": service, "key": key]) { attributes, error in
            guard let value = library.lookup(library.schema, attributes, nil, &error) else {
                return nil
            }
            defer { library.unrefValue(UnsafeMutableRawPointer(value)) }
            var count: gsize = 0
            guard let bytes = library.bytes(value, &count) else {
                return Data()
            }
            return Data(bytes: bytes, count: Int(count))
        }
    }

    /// Stores or replaces the secret for `service` and `key`. The file has no place for `contentType`.
    func write(_ value: Data, contentType: String, service: String, key: String) throws(SecretsError) {
        let library = try Self.library()
        let secret = value.withUnsafeBytes { bytes in
            library.makeValue(
                bytes.baseAddress?.assumingMemoryBound(to: gchar.self) ?? UnsafePointer(Self.noBytes),
                gssize(bytes.count),
                contentType
            )
        }
        defer { library.unrefValue(UnsafeMutableRawPointer(secret)) }
        try library.withAttributes(["service": service, "key": key]) { attributes, error in
            _ = library.store(library.schema, attributes, nil, "\(key) (\(service))", secret, nil, &error)
        }
    }

    /// Deletes the secret for `service` and `key`, if there's one.
    func delete(service: String, key: String) throws(SecretsError) {
        let library = try Self.library()
        try library.withAttributes(["service": service, "key": key]) { attributes, error in
            _ = library.clear(library.schema, attributes, nil, &error)
        }
    }

    /// Returns the keys of all the secrets of `service`.
    func keys(service: String) throws(SecretsError) -> [String] {
        let library = try Self.library()
        return try library.withAttributes(["service": service]) { attributes, error in
            let items = library.search(library.schema, attributes, LibSecret.searchAll, nil, &error)
            defer { g_list_free_full(items, g_object_unref) }
            var keys: [String] = []
            var element = items
            while let item = element {
                if let table = library.attributes(item.pointee.data) {
                    if let key = g_hash_table_lookup(table, "key") {
                        keys.append(String(cString: key.assumingMemoryBound(to: gchar.self)))
                    }
                    g_hash_table_unref(table)
                }
                element = item.pointee.next
            }
            return keys
        }
    }

    /// What an empty secret points to, since `libsecret` takes no null pointer.
    private nonisolated(unsafe) static let noBytes = UnsafeMutablePointer<gchar>.allocate(capacity: 1)

    /// Returns `libsecret`, if the portal can give it a key.
    ///
    /// - Throws: ``SecretsError/unavailable(_:)`` if the portal has no `Secret`, as when the desktop has no keyring, or
    ///   if `libsecret` isn't installed.
    private static func library() throws(SecretsError) -> LibSecret {
        // Without a portal, `libsecret` says only that something failed. A test gives it a key of its own.
        if Sandbox.isFlatpak {
            guard DBus.sessionBus != nil else {
                throw .unavailable(.noSessionBus)
            }
            switch DesktopPortal.support(for: interface) {
            case .version: break
            case .missing: throw .unavailable(.noSecretService)
            case let .failed(message): throw .failed("the portal didn't answer: \(message)")
            }
        }
        guard let library = LibSecret.shared else {
            throw .unavailable(.noSecretService)
        }
        return library
    }
}

// MARK: - LibSecret

/// The functions of `libsecret` that ``PortalSecretStore`` uses, found when the application runs.
///
/// WebKitGTK already brings the library into the process, so opening it takes nothing more, and building SwiftDuet
/// doesn't need its headers. The functions are safe to call from any thread.
private struct LibSecret: @unchecked Sendable {
    /// `SecretSchema`, `SecretValue` and `GHashTable`, which Swift sees as opaque.
    typealias Schema = OpaquePointer
    typealias Value = OpaquePointer
    typealias Attributes = OpaquePointer
    /// Where the functions leave their error.
    typealias ErrorPointer = UnsafeMutablePointer<UnsafeMutablePointer<GError>?>

    /// `SECRET_SEARCH_ALL`, without which a search gives a single item.
    static let searchAll: CInt = 1 << 1

    /// The library, or `nil`, with a warning, if it can't be opened.
    static let shared = LibSecret()

    /// The type of ``lookup``.
    typealias Lookup = @convention(c) (Schema, Attributes, OpaquePointer?, ErrorPointer) -> Value?
    /// The type of ``store``.
    typealias Store = @convention(c) (
        Schema,
        Attributes,
        UnsafePointer<gchar>?,
        UnsafePointer<gchar>,
        Value,
        OpaquePointer?,
        ErrorPointer
    ) -> gboolean
    /// The type of ``clear``.
    typealias Clear = @convention(c) (Schema, Attributes, OpaquePointer?, ErrorPointer) -> gboolean
    /// The type of ``search``.
    typealias Search = @convention(c) (
        Schema,
        Attributes,
        CInt,
        OpaquePointer?,
        ErrorPointer
    ) -> UnsafeMutablePointer<GList>?
    /// The type of ``attributes``.
    typealias GetAttributes = @convention(c) (UnsafeMutableRawPointer?) -> Attributes?
    /// The type of ``makeValue``.
    typealias MakeValue = @convention(c) (UnsafePointer<gchar>, gssize, UnsafePointer<gchar>) -> Value
    /// The type of ``bytes``.
    typealias GetBytes = @convention(c) (Value, UnsafeMutablePointer<gsize>) -> UnsafePointer<gchar>?
    /// The type of ``unrefValue``.
    typealias UnrefValue = @convention(c) (UnsafeMutableRawPointer) -> Void

    /// `secret_password_lookupv_binary_sync`.
    let lookup: Lookup
    /// `secret_password_storev_binary_sync`.
    let store: Store
    /// `secret_password_clearv_sync`.
    let clear: Clear
    /// `secret_password_searchv_sync`.
    let search: Search
    /// `secret_retrievable_get_attributes`.
    let attributes: GetAttributes
    /// `secret_value_new`.
    let makeValue: MakeValue
    /// `secret_value_get`.
    let bytes: GetBytes
    /// `secret_value_unref`.
    let unrefValue: UnrefValue
    /// The schema of SwiftDuet's secrets, whose attributes are two strings, `service` and `key`.
    let schema: Schema

    /// Opens the library, which stays open until the process exits.
    private init?() {
        guard let handle = dlopen("libsecret-1.so.0", RTLD_NOW) else {
            SDLogger.swiftDuet.warning("libsecret can't be opened: \(String(cString: dlerror()))")
            return nil
        }
        /// The function called `name`, as `type`.
        func function<Function>(_ name: String, as _: Function.Type) -> Function? {
            dlsym(handle, name).map { unsafeBitCast($0, to: Function.self) }
        }
        typealias NewSchema = @convention(c) (UnsafePointer<gchar>, CInt, Attributes) -> Schema?
        guard let lookup = function("secret_password_lookupv_binary_sync", as: Lookup.self),
              let store = function("secret_password_storev_binary_sync", as: Store.self),
              let clear = function("secret_password_clearv_sync", as: Clear.self),
              let search = function("secret_password_searchv_sync", as: Search.self),
              let attributes = function("secret_retrievable_get_attributes", as: GetAttributes.self),
              let makeValue = function("secret_value_new", as: MakeValue.self),
              let bytes = function("secret_value_get", as: GetBytes.self),
              let unrefValue = function("secret_value_unref", as: UnrefValue.self),
              let newSchema = function("secret_schema_newv", as: NewSchema.self) else {
            SDLogger.swiftDuet.warning("libsecret is too old: it lacks a function")
            return nil
        }
        // The values are the attributes' types, of which a string is 0.
        let types = Self.table(["service": nil, "key": nil])
        defer { g_hash_table_unref(types) }
        guard let schema = newSchema(SecretServiceStore.schema, 0, types) else {
            return nil
        }
        self.lookup = lookup
        self.store = store
        self.clear = clear
        self.search = search
        self.attributes = attributes
        self.makeValue = makeValue
        self.bytes = bytes
        self.unrefValue = unrefValue
        self.schema = schema
    }

    /// Calls `body` with a table of `attributes` and with where it leaves its error, which this throws.
    ///
    /// - Throws: ``SecretsError/denied`` if the user dismissed what the desktop asked, or ``SecretsError/failed(_:)``.
    func withAttributes<Result>(
        _ attributes: [String: String],
        _ body: (Attributes, inout UnsafeMutablePointer<GError>?) -> Result
    ) throws(SecretsError) -> Result {
        let table = Self.table(attributes)
        defer { g_hash_table_unref(table) }
        var error: UnsafeMutablePointer<GError>?
        let result = body(table, &error)
        guard let error else {
            return result
        }
        let isCancelled = g_error_matches(error, g_io_error_quark(), gint(G_IO_ERROR_CANCELLED.rawValue)) != 0
        let message = takeMessage(of: error) ?? "unknown error"
        throw isCancelled ? .denied : .failed("libsecret: \(message)")
    }

    /// A table with copies of `entries`, which the caller must unref.
    private static func table(_ entries: [String: String?]) -> Attributes {
        let table = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free)!
        for (key, value) in entries {
            g_hash_table_insert(table, g_strdup(key), value.map { g_strdup($0) })
        }
        return table
    }
}
