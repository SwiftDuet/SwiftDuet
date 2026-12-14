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
    /// On Linux, there's no session bus, no Secret Service on it, or no default collection, as in a session without a
    /// desktop. On macOS, the keychain can't be reached or can't ask the user, as from an SSH session while it's
    /// locked. On Windows, the user's logon session has no credentials, as a network logon's.
    ///
    /// - Parameter reason: What is missing, in English.
    case unavailable(String)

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
