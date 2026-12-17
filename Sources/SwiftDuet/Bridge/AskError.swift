/// An error thrown when a question sent via ``Ask(_:arguments:timeout:)`` fails to produce a usable answer.
public enum AskError: Error {
    /// No handler is registered via `be.answer` for this question name on the page.
    case noAnswer

    /// The answer did not arrive before the timeout expired.
    ///
    /// Late answers are ignored.
    case timeout

    /// The question was abandoned before an answer arrived.
    ///
    /// Raised when the page navigates or reloads, the window closes or switches pages, or the calling task is
    /// cancelled.
    case cancelled

    /// The page's handler threw an error or returned a rejected `Promise`.
    ///
    /// - Parameters:
    ///   - type: The JavaScript error's `name`, such as `TypeError`.
    ///   - message: The JavaScript error's `message`.
    case failed(type: String, message: String)

    /// The question or answer violated the bridge protocol.
    ///
    /// Indicates a programming error: querying a window without a bridge-capable page, passing non-object arguments, or
    /// receiving an answer of the wrong type. Halts execution in debug builds and logs an error before throwing in
    /// release builds.
    ///
    /// - Parameter message: A description of the problem.
    case protocolError(String)
}
