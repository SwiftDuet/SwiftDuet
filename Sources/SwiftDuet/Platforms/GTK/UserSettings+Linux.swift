import Foundation

// MARK: - UserSettings + Linux

extension UserSettings {
    /// Linux user settings store backed by a JSON file in the user's config directory, or `nil` if unconfigured.
    static func platformStore(
        appKit: AppKitUserSettingsConfiguration?,
        win32: Win32UserSettingsConfiguration?,
        linux: LinuxUserSettingsConfiguration?
    ) -> any UserSettingsStore? {
        linux.map { configuration in
            UserSettingsFile.store(
                for: configuration.fileURL(
                    environment: ProcessInfo.processInfo.environment,
                    home: FileManager.default.homeDirectoryForCurrentUser
                )
            )
        }
    }
}
