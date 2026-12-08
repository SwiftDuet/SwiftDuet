import Foundation
import WindowsLayerBindings

// MARK: - URLSchemeRegistration

/// Registers the application's URL schemes, ``Desktop/urlSchemes``, for the current user on Windows, which has no file
/// that declares them: under `HKEY_CURRENT_USER\Software\Classes`, each scheme is a key that says it's a URL protocol,
/// with the command that opens its URLs, the executable that runs, with the URL as its argument.
enum URLSchemeRegistration {
    /// The command with which Windows's shell opens a URL of the application's schemes: the executable, in quotes, and
    /// the URL, `%1`, in quotes.
    ///
    /// - Parameter executable: The executable's path, as Windows writes it.
    static func command(executable: String) -> String {
        "\"\(executable)\" \"%1\""
    }

    /// Registers each scheme for the executable that runs, unless it already is, so that a scheme registered for
    /// another executable, such as an earlier copy of the application, or another application, is taken over. A
    /// scheme that can't be registered gives a warning.
    ///
    /// - Parameter schemes: The schemes, which are valid.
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
