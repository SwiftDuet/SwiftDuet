// MARK: - SecretsError

/// An error thrown when the application's secrets, ``Desktop/secrets``, can't be read or kept.
public enum SecretsError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The application's identifier or the key breaks the rules.
    ///
    /// This is a programming error: using the secrets without a valid ``Desktop/applicationID``, or with a key that
    /// isn't made of lower-case ASCII letters, digits, `.`, `_` and `-`. In debug builds, a programming error stops the
    /// application, so this error is only thrown in release builds, after the problem is written to the log.
    ///
    /// - Parameter message: A description of the problem.
    case invalidName(String)

    /// The secret has more than ``Secrets/maximumSize`` bytes.
    case tooLarge

    /// The system has no store that the application can reach.
    ///
    /// The reason says what is missing, so that the application can tell the user what to do: on Linux, there's no
    /// session bus, no Secret Service on it, or no default collection; on macOS, the keychain can't be reached or can't
    /// ask the user; on Windows, the user's logon session has no credentials. Match `.unavailable` alone when the
    /// reason doesn't matter:
    ///
    /// ```swift
    /// do {
    ///     token = try await Desktop.shared.secrets.string(for: "google.refresh-token")
    /// } catch SecretsError.unavailable(.noSecretService) {
    ///     token = nil
    ///     showHint("Install GNOME Keyring or KWallet to stay signed in.")
    /// } catch SecretsError.unavailable {
    ///     token = nil   // the user signs in again at each launch
    /// }
    /// ```
    ///
    /// - Parameter reason: What is missing.
    case unavailable(UnavailableReason)

    /// The user refused: denied the application the keychain's item on macOS, or closed the Secret Service's prompt to
    /// unlock a collection on Linux, which also ends this way when the service can't show it, as without a display.
    case denied

    /// The store failed. The error is written to SwiftDuet's log too.
    ///
    /// - Parameter message: What the system said, in English, with the function that failed.
    case failed(String)

    /// A description of the error, in English.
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
    /// What is missing when the system's store of secrets can't be reached, the reason of
    /// ``SecretsError/unavailable(_:)``.
    ///
    /// Each platform has reasons of its own, and never throws another's.
    enum UnavailableReason: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// On Linux, the process has no session bus, as in a session without a desktop or over SSH.
        case noSessionBus

        /// On Linux, no program on the session bus provides the Secret Service, `org.freedesktop.secrets`, nor can the
        /// bus start one: neither GNOME Keyring nor KWallet, nor another, such as KeePassXC, is installed or has it on.
        case noSecretService

        /// On Linux, the Secret Service has no default collection, the one that its alias `default` names, usually the
        /// login keyring, in which the secrets are kept.
        case noDefaultCollection

        /// On macOS, the keychain is locked and can't ask the user to unlock it, as from an SSH session.
        case lockedKeychain

        /// On macOS, the user has no keychain, or no default keychain.
        case noKeychain

        /// On Windows, the user's logon session has no credentials, as a network logon's.
        case noLogonSession

        /// What is missing, in English.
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
