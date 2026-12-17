// MARK: - BundlerError

/// An error that stops `sd-cli bundle`, formatted for CLI output without a tool prefix or trailing full stop (printed
/// as `sd-cli bundle: <message>`):
///
/// ```swift
/// throw BundlerError("profile not selected or not found")
/// ```
public struct BundlerError: Error, Equatable, CustomStringConvertible {
    /// Error description without tool prefix.
    public let message: String

    /// Formatted error description matching ``message``.
    public var description: String {
        message
    }

    /// Creates a bundler error.
    ///
    /// - Parameter message: Description of the failure and any recommended remedy.
    public init(_ message: String) {
        self.message = message
    }
}
