import Foundation

// MARK: - UserSettings

/// The user's settings: values that the application keeps between launches, by key, where each platform keeps them.
///
/// The application's settings are ``Desktop/userSettings``, which you configure once, when the application starts,
/// before using them. The configuration says where each platform keeps them: on macOS, in a domain of the user
/// defaults; on Windows, in a key of the registry under `HKEY_CURRENT_USER`; on Linux, in a JSON file in the user's
/// configuration directory. Give `nil` for a platform the application doesn't run on: there, the settings live only in
/// memory, and nothing is saved.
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
/// Then read and write them by key, like a dictionary. Assigning `nil` removes a setting.
///
/// ```swift
/// Desktop.shared.userSettings["showConfirmDialog"] = false
/// if Desktop.shared.userSettings["showConfirmDialog"] != false {
///     // Ask before closing.
/// }
/// ```
///
/// The settings are read from the platform's store when they're created, and kept in memory: reading them never goes to
/// the disk, and changes made outside the application while it runs, such as by another of its processes, aren't seen.
/// Each change is saved at once on macOS and on Windows. On Linux, the changes made in one turn of the event loop are
/// written to the file together, after it, and those left are written before the application terminates.
///
/// Using ``Desktop/userSettings`` before configuring it is a programming error, because the settings saved by earlier
/// launches wouldn't be there yet; so is a key that is empty, a key that differs only in case from another, which
/// Windows's registry takes for the same, and a `Double` that isn't finite. A setting that can't be saved, such as when
/// the disk is full, stays in memory, with an error in the log.
@MainActor
public final class UserSettings {
    /// The settings, by key.
    private var values: [String: UserSetting]

    /// Where the settings are kept, or `nil` if they aren't saved on this platform.
    private let store: any UserSettingsStore?

    /// Whether the settings were configured. Using them otherwise is a programming error.
    private let isConfigured: Bool

    /// Whether using the settings before they were configured has been reported, which is done once.
    private var hasReportedUse = false

    /// Creates the settings that each platform keeps where its configuration says, and reads them.
    ///
    /// Assign them to ``Desktop/userSettings`` when the application starts, before reading or writing any. Each
    /// configuration is checked on every platform, so that a mistake in Windows's shows on macOS too: one that names no
    /// place, such as an empty name, is a programming error, and then nothing is saved on that platform.
    ///
    /// - Parameters:
    ///   - appKit: Where macOS keeps the settings, or `nil` not to save them on macOS.
    ///   - win32: Where Windows keeps the settings, or `nil` not to save them on Windows.
    ///   - linux: Where Linux keeps the settings, or `nil` not to save them on Linux.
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

    /// Creates settings kept in `store`, or only in memory for `nil`, and reads them.
    init(store: any UserSettingsStore?, isConfigured: Bool = true) {
        self.store = store
        self.isConfigured = isConfigured
        values = store?.load() ?? [:]
    }

    /// Creates the settings that ``Desktop/userSettings`` has before it's configured, which only live in memory.
    static func unconfigured() -> UserSettings {
        .init(store: nil, isConfigured: false)
    }

    // MARK: Settings

    /// The setting with the given key, or `nil` if there's none.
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
    /// An empty key is a programming error, and so are a key that differs only in case from another setting's, such as
    /// `zoom` beside `Zoom`, which Windows's registry takes for the same, and a `Double` that isn't finite; the
    /// settings don't change.
    ///
    /// - Parameter key: The setting's key.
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

    /// The keys of every setting, in alphabetical order.
    ///
    /// Only the settings whose values are of ``UserSetting``'s types are listed. On macOS, the application's standard
    /// domain of the user defaults also has those that AppKit and WebKit keep there; see
    /// ``AppKitUserSettingsConfiguration/suiteName``.
    public var allKeys: [String] {
        checkConfigured()
        return values.keys.sorted()
    }

    /// Removes every setting, those that ``allKeys`` lists.
    public func removeAll() {
        checkConfigured()
        let keys = values.keys.sorted()
        values.removeAll()
        store?.removeAll(keys)
    }

    /// Reports a programming error, once, if the settings are used before they were configured.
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

/// Where a platform keeps the user's settings. Each port provides its own, through `UserSettings.platformStore`.
@MainActor
protocol UserSettingsStore: AnyObject {
    /// Reads every setting whose value is of one of ``UserSetting``'s types.
    func load() -> [String: UserSetting]

    /// Saves a setting.
    func write(_ value: UserSetting, for key: String)

    /// Removes a setting, if there is one.
    func remove(_ key: String)

    /// Removes the given settings, which are all those that ``load()`` read or were written since.
    func removeAll(_ keys: [String])
}
