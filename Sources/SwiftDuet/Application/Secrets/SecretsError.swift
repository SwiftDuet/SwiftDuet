// MARK: - SecretsError

/// Error thrown by ``Desktop/secrets`` when reading, writing, or deleting stored secrets fails.
public enum SecretsError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Invalid application identifier or secret key format.
    ///
    /// Logs a programming error in debug builds (terminating execution); thrown in release builds when using secrets
    /// without a valid ``Desktop/applicationID`` or with a key containing characters outside `a...z`, `0...9`, `.`,
    /// `_`, and `-`.
    ///
    /// - Parameter message: Description of the naming violation.
    case invalidName(String)

    /// Secret exceeds ``Secrets/maximumSize`` bytes.
    case tooLarge

    /// Platform secret store is unavailable in the current environment.
    ///
    /// Inspect the associated ``UnavailableReason`` if you need platform-specific remediation messaging, or match
    /// `.unavailable` broadly:
    ///
    /// ```swift
    /// do {
    ///     token = try await Desktop.shared.secrets.string(for: "google.refresh-token")
    /// } catch SecretsError.unavailable(.noSecretService) {
    ///     token = nil
    ///     showHint("Install GNOME Keyring or KWallet to stay signed in.")
    /// } catch SecretsError.unavailable {
    ///     token = nil   // user signs in again at each launch
    /// }
    /// ```
    ///
    /// - Parameter reason: Underlying availability cause.
    case unavailable(UnavailableReason)

    /// Access denied by the user or prompt cancellation (for example, denying macOS keychain access or dismissing the
    /// Linux Secret Service unlock prompt, including non-interactive environments without a display).
    case denied

    /// Underlying platform store operation failed (also logged to ``SDLogger/swiftDuet``).
    ///
    /// - Parameter message: System error details including the failing API call.
    case failed(String)

    /// Human-readable error description in English.
    public var description: String {
        switch self {
        case let .invalidName(message):
            "the name of a secret breaks the rules: \(message)"
        case .tooLarge:
            "the secret has more than \(Secrets.maximumSize) bytes"
        case let .unavailable(reason):
            "the system's store of secrets can't be reached: \(reason)"
        case .denied:
            "the user refused the application the secret"
        case let .failed(message):
            "the system's store of secrets failed: \(message)"
        }
    }
}

// MARK: - UnavailableReason

public extension SecretsError {
    /// Specific reason why the platform secret store could not be reached in ``SecretsError/unavailable(_:)``.
    ///
    /// Each platform produces only its own platform-specific cases.
    enum UnavailableReason: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// On Linux, no D-Bus session bus is available (for instance, headless or SSH sessions).
        case noSessionBus

        /// On Linux, no daemon implements `org.freedesktop.secrets` (such as GNOME Keyring, KWallet, or KeePassXC) or,
        /// in a Flatpak, the desktop's portal has no `org.freedesktop.portal.Secret`.
        case noSecretService

        /// On Linux, the Secret Service daemon has no `default` collection alias configured.
        case noDefaultCollection

        /// On macOS, the keychain is locked and cannot prompt the user interactively (such as in SSH sessions).
        case lockedKeychain

        /// On macOS, no user/default keychain exists.
        case noKeychain

        /// On Windows, the current logon session cannot access Windows Credential Manager (e.g. network logon).
        case noLogonSession

        /// Human-readable cause description in English.
        public var description: String {
            switch self {
            case .noSessionBus:
                "there's no session bus"
            case .noSecretService:
                "there's no Secret Service on the session bus"
            case .noDefaultCollection:
                "the Secret Service has no default collection"
            case .lockedKeychain:
                "the keychain is locked and can't ask the user to unlock it"
            case .noKeychain:
                "the user has no keychain"
            case .noLogonSession:
                "the user's logon session has no credentials"
            }
        }
    }
}
