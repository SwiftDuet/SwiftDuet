@testable import SwiftDuet
import Foundation
import Testing

extension LinuxTests {
    /// The settings on Linux, a JSON file whose format the platform-neutral tests check.
    @MainActor
    struct UserSettingsFileTests {
        @Test func theSettingsAreAFileInTheConfigurationDirectory() {
            let configuration = LinuxUserSettingsConfiguration(directory: "clicker")
            let store = UserSettings.platformStore(appKit: nil, win32: nil, linux: configuration)
            let expected = configuration.fileURL(
                environment: ProcessInfo.processInfo.environment,
                home: FileManager.default.homeDirectoryForCurrentUser
            )
            #expect((store as? UserSettingsFile)?.url == expected.standardizedFileURL)
            #expect(UserSettings.platformStore(appKit: nil, win32: nil, linux: configuration) === store)
            #expect(UserSettings
                .platformStore(appKit: AppKitUserSettingsConfiguration(), win32: nil, linux: nil) == nil)
        }
    }
}
