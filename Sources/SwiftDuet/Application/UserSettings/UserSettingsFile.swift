import Foundation

// MARK: - UserSettingsFile

/// JSON-backed ``UserSettingsStore`` implementation used on Linux (``LinuxUserSettingsConfiguration``).
///
/// Shares one instance per file URL via ``store(for:)`` so concurrent settings never clobber one another. Reads lazily
/// on first load and coalesces writes atomically at the end of the current run-loop turn (flushed synchronously before
/// termination via ``saveAll()``). Unreadable existing files remain read-only in memory to avoid data loss.
@MainActor
final class UserSettingsFile: UserSettingsStore {
    /// Singleton stores keyed by standardised file URL.
    private static var stores: [URL: UserSettingsFile] = [:]

    /// Stores holding pending unsaved modifications.
    private static var unsaved: [ObjectIdentifier: UserSettingsFile] = [:]

    /// Settings JSON file URL.
    let url: URL

    /// In-memory settings snapshot.
    private var values: [String: UserSetting] = [:]

    /// Whether the backing file has been read.
    private var isLoaded = false

    /// Set when an existing file failed to read, preventing writes from overwriting unrecoverable data.
    private var isUnreadable = false

    /// Whether in-memory values have uncommitted modifications.
    private var hasChanges = false

    /// Whether a deferred write task is already scheduled for the current run-loop turn.
    private var isSaveScheduled = false

    /// Creates a settings file store without loading immediately (use ``store(for:)`` to share instances).
    init(url: URL) {
        self.url = url
    }

    /// Returns the shared ``UserSettingsFile`` instance for `url`.
    static func store(for url: URL) -> UserSettingsFile {
        let url = url.standardizedFileURL
        if let store = stores[url] {
            return store
        }
        let store = UserSettingsFile(url: url)
        stores[url] = store
        return store
    }

    /// Flushes all stores with pending unsaved changes immediately.
    static func saveAll() {
        for file in unsaved.values {
            file.save()
        }
    }

    // MARK: Store

    /// Loads settings from disk on first call (missing files return `[:]`; malformed or unreadable files log errors).
    func load() -> [String: UserSetting] {
        if !isLoaded {
            isLoaded = true
            if let read = Self.read(url) {
                values = read
            }
            else {
                isUnreadable = true
                SDLogger.swiftDuet.error(
                    "The user settings in \(url.path) won't be saved, so that the ones it has aren't lost"
                )
            }
        }
        return values
    }

    /// Updates `key` and schedules a coalesced disk write.
    func write(_ value: UserSetting, for key: String) {
        values[key] = value
        scheduleSave()
    }

    /// Deletes `key` and schedules a coalesced disk write.
    func remove(_ key: String) {
        values.removeValue(forKey: key)
        scheduleSave()
    }

    /// Clears all settings and schedules a coalesced disk write.
    func removeAll(_ keys: [String]) {
        values.removeAll()
        scheduleSave()
    }

    /// Schedules an asynchronous write for the end of the current run-loop turn if writable and not already pending.
    private func scheduleSave() {
        guard !isUnreadable else {
            return
        }
        hasChanges = true
        Self.unsaved[ObjectIdentifier(self)] = self
        guard !isSaveScheduled else {
            return
        }
        isSaveScheduled = true
        Task {
            isSaveScheduled = false
            save()
        }
    }

    /// Writes the file, and the directory it's in, if the settings changed since it was last written. A file that is a
    /// symbolic link stays one: the file it leads to is written, even if it doesn't exist yet. If writing fails, the
    /// changes stay unsaved, and are written with the next ones, or before the application terminates.
    func save() {
        guard hasChanges, !isUnreadable else {
            return
        }
        let destination = Self.destination(of: url)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Self.encode(values).write(to: destination, options: .atomic)
            hasChanges = false
            Self.unsaved.removeValue(forKey: ObjectIdentifier(self))
        }
        catch {
            SDLogger.swiftDuet.error(
                "The user settings can't be written to \(destination.path): \(ErrorText.describe(error))"
            )
        }
    }

    /// The file that `url` leads to, following its symbolic links one by one, even to a file that doesn't exist yet,
    /// which `resolvingSymlinksInPath()` leaves as the link: `url` itself if it isn't a link. Links that go round are
    /// followed 32 times.
    static func destination(of url: URL) -> URL {
        var current = url
        for _ in 0 ..< 32 {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else {
                break
            }
            current = URL(fileURLWithPath: target, relativeTo: current.deletingLastPathComponent()).absoluteURL
                .standardizedFileURL
        }
        return current.resolvingSymlinksInPath()
    }

    // MARK: JSON

    /// Parses all valid settings from `url` (`[:]` if missing or non-object JSON; `nil` if unreadable).
    static func read(_ url: URL) -> [String: UserSetting]? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return [:]
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        }
        catch {
            SDLogger.swiftDuet.error("The user settings can't be read from \(url.path): \(ErrorText.describe(error))")
            return nil
        }
        do {
            return try decode(data, from: url)
        }
        catch {
            SDLogger.swiftDuet.error(
                "The user settings in \(url.path) aren't a JSON object: \(ErrorText.describe(error))"
            )
            return [:]
        }
    }

    /// Decodes the settings from a file's contents, ignoring invalid entries and reporting them as warnings.
    static func decode(_ data: Data, from url: URL) throws -> [String: UserSetting] {
        let members = try JSONDecoder().decode([String: StoredSetting].self, from: data)
        var values: [String: UserSetting] = [:]
        for (key, member) in members {
            if let value = member.value, !key.isEmpty {
                values[key] = value
            }
            else {
                SDLogger.swiftDuet.warning("The member \"\(key)\" of \(url.path) isn't a user setting, and is left out")
            }
        }
        return values
    }

    /// Encodes the given settings as human-readable JSON with indented formatting and sorted keys.
    static func encode(_ values: [String: UserSetting]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(values.mapValues(StoredSetting.init))
    }
}

// MARK: - StoredSetting

/// A setting as stored in the file: standard JSON values, except raw data, which is stored as a Base64 string inside a
/// JSON object (`{"data": "…"}`).
private struct StoredSetting: Codable {
    /// The decoded setting, or `nil` if the JSON entry is not a valid setting.
    let value: UserSetting?

    /// Wraps a setting for encoding.
    init(_ value: UserSetting) {
        self.value = value
    }

    /// Decodes a setting entry from JSON, returning `nil` for unrecognised or invalid values. Whole numbers that fit in
    /// `Int` (such as `1.0` and `1e2`) are stored as integers.
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        value =
            if let value = try? container.decode(Bool.self) {
                .bool(value)
            }
            else if let value = try? container.decode(Int.self) {
                .int(value)
            }
            else if let value = try? container.decode(Double.self) {
                .double(value)
            }
            else if let value = try? container.decode(String.self) {
                .string(value)
            }
            else if let value = try? container.decode([String].self) {
                .strings(value)
            }
            else if let value = try? container.decode(DataMember.self) {
                .data(value.data)
            }
            else {
                nil
            }
    }

    /// Encodes the setting to JSON.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case let .bool(value):
            try container.encode(value)
        case let .int(value):
            try container.encode(value)
        case let .double(value):
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .strings(value):
            try container.encode(value)
        case let .data(value):
            try container.encode(DataMember(data: value))
        case nil:
            try container.encodeNil()
        }
    }
}

// MARK: - DataMember

/// Raw data as stored in JSON: an object containing a Base64-encoded `"data"` field.
private struct DataMember: Codable {
    /// The raw data, Base64-encoded by `JSONEncoder`.
    let data: Data
}
