import Foundation

// MARK: - URLSchemeRegistration

/// Registers the application's ``Desktop/urlSchemes`` in `HKEY_CURRENT_USER\Software\Classes` so Windows routes those
/// URLs to this executable with the URL passed as its argument.
enum URLSchemeRegistration {
    /// Builds the shell `open` command string (`"<executable>" "%1"`).
    ///
    /// - Parameter executable: Windows path to the executable.
    static func command(executable: String) -> String {
        "\"\(executable)\" \"%1\""
    }

    /// Registers each scheme to launch the running executable unless already pointing to it (updating stale paths from
    /// previous installs or other apps). Logs a warning if registration fails.
    ///
    /// - Parameter schemes: Valid URL schemes to register.
    static func register(_ schemes: [String]) {
        guard !schemes.isEmpty, let executable = Bundle.main.executableURL?.windowsPath else {
            return
        }
        let command = Self.command(executable: executable)
        for scheme in schemes {
            let key = UserRegistryKey(path: #"Software\Classes\"# + scheme)
            let commandKey = UserRegistryKey(path: key.path + #"\shell\open\command"#)
            do {
                let isRegistered = try key.values()["URL Protocol"] != nil
                    && commandKey.values()[""] == .string(command)
                if isRegistered {
                    continue
                }
                try key.setValue(.string("URL:\(scheme)"), named: "")
                try key.setValue(.string(""), named: "URL Protocol")
                try commandKey.setValue(.string(command), named: "")
                SDLogger.swiftDuet.info("The URLs of \(scheme) open with \(executable)")
            }
            catch {
                SDLogger.swiftDuet.warning("The URL scheme \(scheme) can't be registered: \(error)")
            }
        }
    }
}
