@testable import SwiftDuet
import Foundation
import Testing

@MainActor
struct UserSettingsTests {
    // MARK: Values

    @Test func literalsMakeTheirCases() {
        let values: [UserSetting] = [false, 3, 1.25, "Dark", ["a", "b"]]
        #expect(values == [.bool(false), .int(3), .double(1.25), .string("Dark"), .strings(["a", "b"])])
    }

    @Test func eachCaseHasItsValue() {
        #expect(UserSetting.bool(true).bool == true)
        #expect(UserSetting.string("x").string == "x")
        #expect(UserSetting.strings(["x"]).strings == ["x"])
        #expect(UserSetting.data(Data([1, 2])).data == Data([1, 2]))
        #expect(UserSetting.bool(true).string == nil)
        #expect(UserSetting.string("x").int == nil)
        #expect(UserSetting.int(1).bool == nil)
    }

    @Test func numbersAreReadAsEitherKind() {
        #expect(UserSetting.int(2).double == 2)
        #expect(UserSetting.double(2).int == 2)
        #expect(UserSetting.double(2.5).int == nil)
        #expect(UserSetting.double(1e300).int == nil)
        #expect(UserSetting.double(2.5).double == 2.5)
    }

    @Test func numbersAreReadFromTexts() {
        #expect(UserSetting.string("1.25").double == 1.25)
        #expect(UserSetting.string(1e-7.description).double == 1e-7)
        #expect(UserSetting.string("42").int == 42)
        #expect(UserSetting.string("2.0").int == 2)
        #expect(UserSetting.string("2.5").int == nil)
        #expect(UserSetting.string("nan").double == nil)
        #expect(UserSetting.string("inf").double == nil)
        #expect(UserSetting.string("1,5").double == nil)
        #expect(UserSetting.string("1.25") != .double(1.25))
    }

    @Test func numbersWithTheSameValueAreEqual() {
        #expect(UserSetting.int(1) == .double(1))
        #expect(UserSetting.double(1) == .int(1))
        #expect(UserSetting.int(1) != .double(1.5))
        #expect(UserSetting.int(1) != .bool(true))
        #expect(UserSetting.string("1") != .int(1))
    }

    @Test func optionalSettingsCompareWithLiterals() {
        let settings = UserSettings(store: nil)
        settings["showConfirmDialog"] = false
        #expect(settings["showConfirmDialog"] == false)
        #expect(settings["missing"] != false)
    }

    // MARK: Settings

    @Test func settingsAreReadFromTheStoreWhenCreated() {
        let store = MemoryStore(["zoom": 1.5, "name": "Clicker"])
        let settings = UserSettings(store: store)
        #expect(settings["zoom"] == 1.5)
        #expect(settings.allKeys == ["name", "zoom"])
    }

    @Test func changesGoToTheStore() {
        let store = MemoryStore([:])
        let settings = UserSettings(store: store)
        settings["a"] = true
        settings["b"] = 2
        settings["a"] = nil
        #expect(store.values == ["b": 2])
        #expect(store.operations == ["write a", "write b", "remove a"])
    }

    @Test func removeAllRemovesEveryKeyInTheStore() {
        let store = MemoryStore(["b": 2, "a": 1])
        let settings = UserSettings(store: store)
        settings.removeAll()
        #expect(settings.allKeys.isEmpty)
        #expect(store.values.isEmpty)
        #expect(store.operations == ["remove all a, b"])
    }

    @Test func settingsWithoutAStoreLiveInMemory() {
        let errors = recordingProgrammingErrors {
            let settings = UserSettings(store: nil)
            settings["a"] = "x"
            #expect(settings["a"] == "x")
            #expect(settings.allKeys == ["a"])
        }
        #expect(errors.isEmpty)
    }

    @Test func usingSettingsBeforeConfiguringThemIsAProgrammingError() {
        let errors = recordingProgrammingErrors {
            let settings = UserSettings.unconfigured()
            settings["a"] = 1
            #expect(settings["a"] == 1)
        }
        // Once, however often they're used.
        #expect(errors.count == 1)
        #expect(errors.allSatisfy { $0.contains("before it was configured") })
    }

    @Test func anEmptyKeyIsAProgrammingError() {
        let store = MemoryStore([:])
        let errors = recordingProgrammingErrors {
            UserSettings(store: store)[""] = 1
        }
        #expect(errors == ["A user setting's key is empty"])
        #expect(store.operations.isEmpty)
    }

    @Test func aNumberThatIsNotFiniteIsAProgrammingError() {
        let store = MemoryStore([:])
        let settings = UserSettings(store: store)
        let errors = recordingProgrammingErrors {
            settings["zoom"] = .double(.nan)
            settings["size"] = .double(.infinity)
        }
        #expect(errors.count == 2)
        #expect(settings.allKeys.isEmpty)
        #expect(store.operations.isEmpty)
    }

    // MARK: Configurations

    @Test func configurationsThatNameNoPlaceAreProgrammingErrors() {
        #expect(AppKitUserSettingsConfiguration().problem == nil)
        #expect(AppKitUserSettingsConfiguration(suiteName: "com.example.settings").problem == nil)
        #expect(AppKitUserSettingsConfiguration(suiteName: "").problem != nil)
        #expect(AppKitUserSettingsConfiguration(suiteName: "NSGlobalDomain").problem != nil)
        #expect(Win32UserSettingsConfiguration(company: "Example", application: "Clicker").problem == nil)
        #expect(Win32UserSettingsConfiguration(company: "", application: "Clicker").problem != nil)
        #expect(Win32UserSettingsConfiguration(company: "Example", application: #"A\B"#).problem != nil)
        #expect(LinuxUserSettingsConfiguration(directory: "clicker").problem == nil)
        #expect(LinuxUserSettingsConfiguration(directory: "").problem != nil)
        #expect(LinuxUserSettingsConfiguration(directory: "..").problem != nil)
        #expect(LinuxUserSettingsConfiguration(directory: "a/b").problem != nil)
    }

    @Test func theConfigurationsOfEveryPlatformAreChecked() {
        let errors = recordingProgrammingErrors {
            _ = UserSettings(
                appKit: nil,
                win32: Win32UserSettingsConfiguration(company: "", application: "Clicker"),
                linux: LinuxUserSettingsConfiguration(directory: "a/b")
            )
        }
        #expect(errors.count == 2)
    }

    @Test func windowsKeepsTheSettingsUnderSoftware() {
        let configuration = Win32UserSettingsConfiguration(company: "Example", application: "Clicker")
        #expect(configuration.keyPath == #"Software\Example\Clicker"#)
    }

    @Test func linuxKeepsTheSettingsInTheConfigurationDirectory() {
        let configuration = LinuxUserSettingsConfiguration(directory: "clicker")
        let home = URL(fileURLWithPath: "/home/user", isDirectory: true)
        let file = { (environment: [String: String]) in
            configuration.fileURL(environment: environment, home: home).path(percentEncoded: false)
        }
        #expect(file([:]) == "/home/user/.config/clicker/settings.json")
        #expect(file(["XDG_CONFIG_HOME": "/srv/config"]) == "/srv/config/clicker/settings.json")
        #expect(file(["XDG_CONFIG_HOME": "relative"]) == "/home/user/.config/clicker/settings.json")
        #expect(file(["XDG_CONFIG_HOME": ""]) == "/home/user/.config/clicker/settings.json")
    }

    // MARK: Linux's file

    @Test func theFileKeepsEveryKindOfValue() throws {
        let values: [String: UserSetting] = [
            "bool": true,
            "int": -7,
            "double": 1.25,
            "string": "Olá",
            "strings": ["a", ""],
            "none": [],
            "data": .data(Data([0, 1, 254, 255])),
            "path": "/home/user",
        ]
        let data = try UserSettingsFile.encode(values)
        #expect(try UserSettingsFile.decode(data, from: Self.someFile) == values)
    }

    @Test func theFileIsJSONThatPeopleCanRead() throws {
        let data = try UserSettingsFile.encode(["zoom": 1.25, "show": false, "thumbnail": .data(Data([1, 2, 3]))])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text == """
        {
          "show" : false,
          "thumbnail" : {
            "data" : "AQID"
          },
          "zoom" : 1.25
        }
        """)
    }

    @Test func aWholeDoubleReadsBackAsAnEqualInteger() throws {
        let data = try UserSettingsFile.encode(["zoom": 2.0])
        let value = try UserSettingsFile.decode(data, from: Self.someFile)["zoom"]
        #expect(value == .int(2))
        #expect(value == 2.0)
        #expect(value?.double == 2)
    }

    @Test func membersThatAreNotSettingsAreLeftOut() throws {
        let json = #"{"ok": 1, "object": {"a": 1}, "mixed": [1, "a"], "null": null, "": true}"#
        #expect(try UserSettingsFile.decode(Data(json.utf8), from: Self.someFile) == ["ok": 1])
    }

    @Test func aFileThatIsNotAnObjectHasNoSettings() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appending(path: "settings.json")
            try Data("[1, 2]".utf8).write(to: url)
            #expect(UserSettingsFile.read(url) == [:])
            #expect(UserSettingsFile.read(directory.appending(path: "missing.json")) == [:])
        }
    }

    @Test func theFileIsWrittenAfterTheTurnAndCreatesItsDirectory() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appending(path: "clicker/settings.json")
            let settings = UserSettings(store: UserSettingsFile(url: url))
            settings["a"] = 1
            settings["b"] = "x"
            #expect(!FileManager.default.fileExists(atPath: url.path))
            var turns = 0
            while !FileManager.default.fileExists(atPath: url.path), turns < 100 {
                await Task.yield()
                turns += 1
            }
            #expect(UserSettingsFile.read(url) == ["a": 1, "b": "x"])
            settings["a"] = nil
            UserSettingsFile.saveAll()
            #expect(UserSettingsFile.read(url) == ["b": "x"])
            #expect(UserSettings(store: UserSettingsFile(url: url)).allKeys == ["b"])
        }
    }

    @Test func settingsThatShareAFileKeepEachOthersChanges() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appending(path: "settings.json")
            let first = UserSettings(store: UserSettingsFile.store(for: url))
            let second = UserSettings(store: UserSettingsFile.store(for: url))
            first["a"] = 1
            second["b"] = 2
            UserSettingsFile.saveAll()
            #expect(UserSettingsFile.read(url) == ["a": 1, "b": 2])
        }
    }

    // Linux's file, with POSIX permissions and a symbolic link, which Windows doesn't have or lets only an
    // administrator make.
    #if !os(Windows)
        @Test func aFileThatCannotBeReadIsNotWritten() throws {
            try withTemporaryDirectory { directory in
                let url = directory.appending(path: "settings.json")
                try UserSettingsFile.encode(["kept": true]).write(to: url)
                try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: url.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
                let settings = UserSettings(store: UserSettingsFile(url: url))
                settings["new"] = 1
                UserSettingsFile.saveAll()
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                #expect(UserSettingsFile.read(url) == ["kept": true])
            }
        }

        @Test func aFileThatIsALinkStaysOne() throws {
            try withTemporaryDirectory { directory in
                let target = directory.appending(path: "dotfiles/settings.json")
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try UserSettingsFile.encode([:]).write(to: target)
                let link = directory.appending(path: "settings.json")
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
                UserSettings(store: UserSettingsFile(url: link))["a"] = 1
                UserSettingsFile.saveAll()
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
                #expect(UserSettingsFile.read(target) == ["a": 1])
            }
        }

        @Test func aLinkToAFileThatDoesntExistYetStaysOne() throws {
            try withTemporaryDirectory { directory in
                let target = directory.appending(path: "dotfiles/settings.json")
                let middle = directory.appending(path: "middle.json")
                let link = directory.appending(path: "settings.json")
                try FileManager.default.createSymbolicLink(
                    atPath: middle.path,
                    withDestinationPath: "dotfiles/settings.json"
                )
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: middle)
                UserSettings(store: UserSettingsFile(url: link))["a"] = 1
                UserSettingsFile.saveAll()
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == middle.path)
                #expect(try FileManager.default
                    .destinationOfSymbolicLink(atPath: middle.path) == "dotfiles/settings.json")
                #expect(UserSettingsFile.read(target) == ["a": 1])
            }
        }

        @Test func aWriteThatFailsIsTriedAgainBeforeTerminating() throws {
            try withTemporaryDirectory { directory in
                let url = directory.appending(path: "settings.json")
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
                defer {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
                }
                UserSettings(store: UserSettingsFile(url: url))["a"] = 1
                UserSettingsFile.saveAll()
                #expect(!FileManager.default.fileExists(atPath: url.path))
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
                UserSettingsFile.saveAll()
                #expect(UserSettingsFile.read(url) == ["a": 1])
            }
        }
    #endif

    @Test func keysThatDifferOnlyInCaseAreAProgrammingError() {
        let store = MemoryStore(["Zoom": 1])
        let settings = UserSettings(store: store)
        let errors = recordingProgrammingErrors {
            settings["zoom"] = 2
            settings["ZOOM"] = nil
        }
        #expect(errors.count == 2)
        #expect(settings.allKeys == ["Zoom"])
        #expect(store.operations.isEmpty)
        settings["Zoom"] = 3
        #expect(settings["Zoom"] == 3)
    }

    // MARK: Support

    /// A file's URL, for the warnings of decoding.
    private static let someFile = URL(fileURLWithPath: "/tmp/settings.json")

    /// Runs `body` handling programming errors as in release builds, and returns the errors reported.
    private func recordingProgrammingErrors(_ body: () -> Void) -> [String] {
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }

    /// Calls `body` with a new directory, which is deleted afterwards.
    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    /// Calls `body`, which may suspend, with a new directory, which is deleted afterwards.
    private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }
}

// MARK: - MemoryStore

/// A store that keeps the settings in memory, and remembers what it was asked to do.
@MainActor
private final class MemoryStore: UserSettingsStore {
    var values: [String: UserSetting]
    var operations: [String] = []

    /// Creates a store with some settings.
    init(_ values: [String: UserSetting]) {
        self.values = values
    }

    /// Returns the settings.
    func load() -> [String: UserSetting] {
        values
    }

    /// Changes a setting, and remembers it.
    func write(_ value: UserSetting, for key: String) {
        values[key] = value
        operations.append("write \(key)")
    }

    /// Removes a setting, and remembers it.
    func remove(_ key: String) {
        values.removeValue(forKey: key)
        operations.append("remove \(key)")
    }

    /// Removes the given settings, and remembers it.
    func removeAll(_ keys: [String]) {
        for key in keys {
            values.removeValue(forKey: key)
        }
        operations.append("remove all \(keys.joined(separator: ", "))")
    }
}
