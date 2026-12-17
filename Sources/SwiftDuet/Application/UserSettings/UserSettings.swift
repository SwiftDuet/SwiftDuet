import Foundation

// MARK: - UserSettings

/// Persistent user preferences keyed by name and backed by each platform's native settings store.
///
/// Configure ``Desktop/userSettings`` once at startup before reading or writing values. Each platform parameter
/// specifies its storage location: a user-defaults domain on macOS, a key under `HKEY_CURRENT_USER` in the Windows
/// Registry, and a JSON file in the user configuration directory on Linux. Passing `nil` for a platform keeps settings
/// in memory only on that platform without persisting them.
///
/// ```swift
/// Desktop.shared.userSettings = UserSettings(
///     appKit: AppKitUserSettingsConfiguration(),
///     win32: Win32UserSettingsConfiguration(company: "Example", application: "Clicker"),
///     linux: LinuxUserSettingsConfiguration(directory: "clicker")
/// )
/// Desktop.shared.delegate = AppDelegate()
/// Desktop.shared.run()
/// ```
///
/// Settings behave like a keyed dictionary thereafter; assigning `nil` removes an entry:
///
/// ```swift
/// Desktop.shared.userSettings["showConfirmDialog"] = false
/// if Desktop.shared.userSettings["showConfirmDialog"] != false {
///     // Ask before closing.
/// }
/// ```
///
/// Values are loaded once at initialisation and served from memory: reads avoid disk I/O, and external writes (such as
/// from another process) are not observed while running. Writes flush immediately on macOS and Windows; on Linux,
/// changes made during an event-loop turn are batched and written together afterwards, with any remaining changes
/// flushed before exit.
///
/// Accessing ``Desktop/userSettings`` before configuration logs a programming error (as previously saved settings are
/// unavailable). Empty keys, case-only key collisions (which collide in the Windows Registry), and non-finite `Double`
/// values are likewise programming errors. If saving fails (for example, because the disk is full), the updated value
/// remains in memory and the failure is logged.
@MainActor
public final class UserSettings {
    /// Cached settings indexed by key.
    private var values: [String: UserSetting]

    /// Platform storage backend, or `nil` when persistence is disabled on this platform.
    private let store: any UserSettingsStore?

    /// Whether settings have been configured (unconfigured access logs a programming error).
    private let isConfigured: Bool

    /// Ensures unconfigured usage is reported at most once.
    private var hasReportedUse = false

    /// Creates a user settings store using the given per-platform storage locations and loads existing values.
    ///
    /// Assign the result to ``Desktop/userSettings`` at startup before reading or writing any entries. All three
    /// platform configurations are validated regardless of host OS so misconfigurations surface early; invalid
    /// locations (such as empty names) trigger a programming error and disable persistence on that platform.
    ///
    /// - Parameters:
    ///   - appKit: macOS persistence location, or `nil` to disable persistence on macOS.
    ///   - win32: Windows Registry persistence location, or `nil` to disable persistence on Windows.
    ///   - linux: Linux JSON file persistence location, or `nil` to disable persistence on Linux.
    public convenience init(
        appKit: AppKitUserSettingsConfiguration?,
        win32: Win32UserSettingsConfiguration?,
        linux: LinuxUserSettingsConfiguration?
    ) {
        for problem in [appKit?.problem, win32?.problem, linux?.problem].compactMap(\.self) {
            programmingError(problem)
        }
        let store = Self.platformStore(
            appKit: appKit?.problem == nil ? appKit : nil,
            win32: win32?.problem == nil ? win32 : nil,
            linux: linux?.problem == nil ? linux : nil
        )
        self.init(store: store)
    }

    /// Creates settings backed by `store` (or in-memory only when `nil`) and loads initial values.
    init(store: any UserSettingsStore?, isConfigured: Bool = true) {
        self.store = store
        self.isConfigured = isConfigured
        values = store?.load() ?? [:]
    }

    /// Creates the default in-memory instance used before ``Desktop/userSettings`` is configured.
    static func unconfigured() -> UserSettings {
        .init(store: nil, isConfigured: false)
    }

    // MARK: Settings

    /// Accesses the setting for `key`, or `nil` if unset.
    ///
    /// Assigning a value saves it; assigning `nil` removes the setting.
    ///
    /// ```swift
    /// let settings = Desktop.shared.userSettings
    /// settings["zoom"] = 1.25
    /// let zoom = settings["zoom"]?.double ?? 1
    /// settings["zoom"] = nil
    /// ```
    ///
    /// Empty keys, case-only key collisions (e.g. `zoom` alongside `Zoom`, which collide in the Windows Registry), and
    /// non-finite `Double` values log a programming error and leave settings unchanged.
    ///
    /// - Parameter key: Setting key.
    public subscript(key: String) -> UserSetting? {
        get {
            checkConfigured()
            return values[key]
        }
        set {
            checkConfigured()
            guard !key.isEmpty else {
                programmingError("A user setting's key is empty")
                return
            }
            if let other = values.keys.first(where: { $0 != key && $0.caseInsensitiveCompare(key) == .orderedSame }) {
                programmingError(
                    "The user setting \"\(key)\" differs only in case from \"\(other)\", which Windows's registry takes "
                        + "for the same"
                )
                return
            }
            guard let newValue else {
                values.removeValue(forKey: key)
                store?.remove(key)
                return
            }
            guard newValue.isStorable else {
                programmingError("The user setting \"\(key)\" is \(newValue), which isn't finite")
                return
            }
            values[key] = newValue
            store?.write(newValue, for: key)
        }
    }

    /// Sorted list of all setting keys whose values are valid ``UserSetting`` types.
    ///
    /// On macOS, using the standard `UserDefaults` domain also exposes internal AppKit and WebKit keys; see
    /// ``AppKitUserSettingsConfiguration/suiteName``.
    public var allKeys: [String] {
        checkConfigured()
        return values.keys.sorted()
    }

    /// Deletes all settings returned by ``allKeys``.
    public func removeAll() {
        checkConfigured()
        let keys = values.keys.sorted()
        values.removeAll()
        store?.removeAll(keys)
    }

    /// Logs a programming error once if settings are accessed before ``Desktop/userSettings`` has been configured.
    private func checkConfigured() {
        if !isConfigured, !hasReportedUse {
            hasReportedUse = true
            programmingError(
                "Desktop.shared.userSettings was used before it was configured, so the settings of earlier launches "
                    + "aren't there and nothing is saved: assign it UserSettings(appKit:win32:linux:) first"
            )
        }
    }
}

// MARK: - UserSettingsStore

/// Platform-neutral persistence backend implemented per OS by `UserSettings.platformStore`.
@MainActor
protocol UserSettingsStore: AnyObject {
    /// Reads all stored entries convertible to ``UserSetting``.
    func load() -> [String: UserSetting]

    /// Persists `value` for `key`.
    func write(_ value: UserSetting, for key: String)

    /// Deletes `key`, if present.
    func remove(_ key: String)

    /// Deletes all entries matching `keys` (the full set loaded or written via this store).
    func removeAll(_ keys: [String])
}
