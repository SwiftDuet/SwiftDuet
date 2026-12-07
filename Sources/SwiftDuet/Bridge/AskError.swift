/// An error thrown when a question asked by an ``Ask(_:arguments:timeout:)`` method gets no usable answer.
public enum AskError: Error {
    /// The page has no handler registered with `be.answer` for the question's name.
    case noAnswer

    /// The answer didn't arrive before the time limit.
    ///
    /// An answer that arrives later is ignored.
    case timeout

    /// The question was abandoned before it was answered.
    ///
    /// This happens when the page navigates to another page or reloads, when the window closes or its page changes, or
    /// when the task that asked is cancelled.
    case cancelled

    /// The page's handler threw an error, or its `Promise` was rejected.
    ///
    /// - Parameters:
    ///   - type: The JavaScript error's `name`, such as `TypeError`.
    ///   - message: The JavaScript error's `message`.
    case failed(type: String, message: String)

    /// The question or its answer broke the rules of the protocol.
    ///
    /// This is a programming error: asking a window without a page that can talk to the backend, passing arguments that
    /// aren't an object, or getting an answer of the wrong type. In debug builds, a programming error stops the
    /// application, so this error is only thrown in release builds, after the problem is written to the log.
    ///
    /// - Parameter message: A description of the problem.
    case protocolError(String)
}
