// MARK: - BundlerError

/// An error that stops `sd-cli bundle`, with the message it prints.
///
/// The messages are sentences without the tool's name or a final full stop, as `sd-cli bundle: <message>` prints them:
///
/// ```swift
/// throw BundlerError("profile not selected or not found")
/// ```
public struct BundlerError: Error, Equatable, CustomStringConvertible {
    /// The message, without the tool's name.
    public let message: String

    /// The message, as ``message`` gives it.
    public var description: String {
        message
    }

    /// Creates an error with its message.
    ///
    /// - Parameter message: What went wrong, and what to do about it if that isn't obvious.
    public init(_ message: String) {
        self.message = message
    }
}
