@testable import SwiftDuet
import Foundation
import Testing

/// The settings on macOS, in a domain of the user defaults of the tests' own.
///
/// They run one at a time, because they share the domain, which is always the same, so that they leave one file in
/// `~/Library/Preferences` at most: deleting a domain's values leaves its file.
@MainActor
@Suite(.serialized)
struct UserDefaultsStoreTests {
    /// The tests' domain.
    private static let domain = "SwiftDuetTests.UserSettings"

    @Test func everyKindOfValueKeepsItsType() {
        withDomain { configuration, _ in
            let values: [String: UserSetting] = [
                "bool": true,
                "one": 1,
                "double": 2.0,
                "string": "Olá",
                "strings": ["a", ""],
                "data": .data(Data([0, 255])),
            ]
            let settings = UserSettings(appKit: configuration, win32: nil, linux: nil)
            for (key, value) in values {
                settings[key] = value
            }
            let read = UserSettings(appKit: configuration, win32: nil, linux: nil)
            #expect(read.allKeys == values.keys.sorted())
            #expect(read["bool"] == .bool(true))
            #expect(read["one"] == .int(1))
            switch read["double"] {
            case .double:
                break
            default:
                Issue.record("A Double read back as \(String(describing: read["double"]))")
            }
            #expect(read["string"] == "Olá")
            #expect(read["strings"] == ["a", ""])
            #expect(read["data"] == .data(Data([0, 255])))
        }
    }

    @Test func valuesOfOtherTypesAreLeftOut() {
        withDomain { configuration, defaults in
            defaults.set(["a": 1], forKey: "dictionary")
            defaults.set([1, 2], forKey: "numbers")
            defaults.set(Date(), forKey: "date")
            defaults.set("x", forKey: "string")
            let settings = UserSettings(appKit: configuration, win32: nil, linux: nil)
            #expect(settings.allKeys == ["string"])
        }
    }

    @Test func removingSettingsKeepsTheOtherValues() {
        withDomain { configuration, defaults in
            defaults.set(["a": 1], forKey: "dictionary")
            let settings = UserSettings(appKit: configuration, win32: nil, linux: nil)
            settings["a"] = 1
            settings["b"] = 2
            settings["a"] = nil
            #expect(defaults.object(forKey: "a") == nil)
            #expect(defaults.integer(forKey: "b") == 2)
            settings.removeAll()
            #expect(defaults.object(forKey: "b") == nil)
            #expect(defaults.dictionary(forKey: "dictionary") != nil)
        }
    }

    @Test func theStandardDomainIsTheApplications() {
        let settings = UserSettings(appKit: AppKitUserSettingsConfiguration(), win32: nil, linux: nil)
        let key = "SwiftDuetTests.\(UUID())"
        settings[key] = true
        defer { UserDefaults.standard.removeObject(forKey: key) }
        #expect(UserDefaults.standard.bool(forKey: key))
        #expect(UserSettings(appKit: AppKitUserSettingsConfiguration(), win32: nil, linux: nil)[key] == true)
    }

    @Test(.enabled(if: Bundle.main.bundleIdentifier != nil, "the tests have a bundle identifier"))
    func theBundleIdentifierAsTheSuiteNameIsAProgrammingError() throws {
        let identifier = try #require(Bundle.main.bundleIdentifier)
        let key = "SwiftDuetTests.\(UUID())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder) {
            UserSettings(
                appKit: AppKitUserSettingsConfiguration(suiteName: identifier),
                win32: nil,
                linux: nil
            )[key] = 1
        }
        #expect(recorder.messages.count == 1)
        #expect(UserDefaults.standard.integer(forKey: key) == 1)
    }

    /// Calls `body` with the tests' domain of the user defaults, empty, and empties it afterwards.
    private func withDomain(_ body: (AppKitUserSettingsConfiguration, UserDefaults) -> Void) {
        guard let defaults = UserDefaults(suiteName: Self.domain) else {
            Issue.record("The user defaults refuse the domain \(Self.domain)")
            return
        }
        defaults.removePersistentDomain(forName: Self.domain)
        defer { defaults.removePersistentDomain(forName: Self.domain) }
        body(AppKitUserSettingsConfiguration(suiteName: Self.domain), defaults)
    }
}
