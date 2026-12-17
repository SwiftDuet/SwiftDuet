import Foundation

// MARK: - UserSettingsFile

/// The user's settings in a JSON file, as Linux keeps them (``LinuxUserSettingsConfiguration``).
///
/// There is one store for each file, ``store(for:)``, so that settings that share a file don't write over each other's
/// changes. The file is read once, and written whole, atomically, after the turn of the event loop in which the
/// settings changed, so that the changes made together are written once. ``saveAll()`` writes those that are left
/// before the application terminates, and those whose writing failed. A file that exists but can't be read is never
/// written, so that the settings it has aren't lost.
@MainActor
final class UserSettingsFile: UserSettingsStore {
    /// The store of each file, by its URL.
    private static var stores: [URL: UserSettingsFile] = [:]

    /// The files whose changes haven't been written yet.
    private static var unsaved: [ObjectIdentifier: UserSettingsFile] = [:]

    /// The file.
    let url: URL

    /// The settings, as the file will have them.
    private var values: [String: UserSetting] = [:]

    /// Whether the file has been read.
    private var isLoaded = false

    /// Whether the file exists but couldn't be read, so that writing it would lose the settings it has.
    private var isUnreadable = false

    /// Whether the settings changed since the file was last written.
    private var hasChanges = false

    /// Whether the file is going to be written after this turn of the event loop.
    private var isSaveScheduled = false

    /// Creates a store of the settings in a file, without reading it. ``store(for:)`` gives the file's only one.
    init(url: URL) {
        self.url = url
    }

    /// The store of a file, the same for every setting that uses it.
    static func store(for url: URL) -> UserSettingsFile {
        let url = url.standardizedFileURL
        if let store = stores[url] {
            return store
        }
        let store = UserSettingsFile(url: url)
        stores[url] = store
        return store
    }

    /// Writes the changes of every file that has some.
    static func saveAll() {
        for file in unsaved.values {
            file.save()
        }
    }

    // MARK: Store

    /// Reads the file, the first time. One that doesn't exist has no settings, and one that isn't a JSON object is
    /// taken for an empty one; one that can't be read has none, and won't be written. Both are errors in the log.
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

    /// Changes a setting, and writes the file after this turn of the event loop.
    func write(_ value: UserSetting, for key: String) {
        values[key] = value
        scheduleSave()
    }

    /// Removes a setting, and writes the file after this turn of the event loop.
    func remove(_ key: String) {
        values.removeValue(forKey: key)
        scheduleSave()
    }

    /// Removes every setting, and writes the file after this turn of the event loop.
    func removeAll(_ keys: [String]) {
        values.removeAll()
        scheduleSave()
    }

    /// Writes the file after this turn of the event loop, unless it's already going to be or can't be.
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

    /// The settings of a file, as ``load()`` reads them: none if it doesn't exist or isn't a JSON object, and `nil` if
    /// it can't be read.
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

    /// The settings of a file's contents, without its members that aren't settings, which are reported as warnings.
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

    /// The contents of a file with the given settings, indented and in the order of their keys, so that people can read
    /// it.
    static func encode(_ values: [String: UserSetting]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(values.mapValues(StoredSetting.init))
    }
}

// MARK: - StoredSetting

/// A setting as the file has it: JSON's own value, except for bytes, which are an object with their Base64 text,
/// `{"data": "…"}`.
private struct StoredSetting: Codable {
    /// The setting, or `nil` if the member isn't one.
    let value: UserSetting?

    /// Wraps a setting to write it.
    init(_ value: UserSetting) {
        self.value = value
    }

    /// Reads a member of the file, which may not be a setting. A number is an integer if it's whole and fits in `Int`,
    /// as `1.0` and `1e2` are.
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

    /// Writes the setting.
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

/// Bytes as the file has them: an object with their Base64 text.
private struct DataMember: Codable {
    /// The bytes, which `JSONEncoder` writes in Base64.
    let data: Data
}
