import Foundation

// MARK: - UserSettings + Linux

extension UserSettings {
    /// The store of the settings on Linux, a JSON file in the user's configuration directory, or `nil` if they aren't
    /// saved on Linux.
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
