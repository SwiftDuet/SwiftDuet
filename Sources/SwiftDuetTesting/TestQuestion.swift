#if DEBUG
    import Foundation
    import SwiftDuet
    import Testing

    // MARK: - TestQuestion

    /// A handle to a single `@Ask` question held by a test, letting you inspect its arguments, verify window state
    /// while it is in flight, and resolve it with an answer, an error, or an immediate timeout.
    ///
    /// Reserve a handle via ``TestPage/question`` before triggering the action that asks the question:
    ///
    /// ```swift
    /// let question = page.question.wantsReceipt()
    /// try page.invoke.buy(.cola)
    /// try await question.asked()
    /// #expect(try page.state.display == "Receipt?")
    /// question.answer(true)
    /// ```
    ///
    /// A held `TestQuestion` takes precedence over any ``TestPage/answer`` handler registered for the same question
    /// until it has been asked once.
    ///
    /// - `Arguments`: `Void` for a parameterless question, the parameter's type for a single parameter, or a named
    ///   tuple for multiple parameters.
    /// - `Answer`: The return type of the `@Ask` method.
    @MainActor
    public final class TestQuestion<Arguments, Answer> {
        /// The question's JavaScript name, such as `wantsReceipt`.
        public let name: String

        /// The name of the window's class, for the errors.
        private let windowName: String
        /// The test page, which holds the question for the test.
        private weak var host: any QuestionHost?
        /// Reads the question's arguments.
        private let read: (__TestPageAskArguments) throws -> Arguments
        /// The question's identifier, once asked.
        private var id: Int?
        /// The question's `ask` message, once asked.
        private var message: Data?

        /// Creates a question that waits to be asked.
        init(
            name: String,
            windowName: String,
            host: any QuestionHost,
            read: @escaping (__TestPageAskArguments) throws -> Arguments
        ) {
            self.name = name
            self.windowName = windowName
            self.host = host
            self.read = read
        }

        /// Whether the window has asked this question.
        public var isAsked: Bool {
            id != nil
        }

        /// Whether this question has been asked and is still awaiting a response.
        ///
        /// Returns `false` before the question is asked, and once it has been answered, failed, expired, or cancelled
        /// (for example, by a reload, disconnection, or task cancellation).
        public var isPending: Bool {
            guard let id, let host else {
                return false
            }
            return host.isPending(id)
        }

        /// Waits until the window asks this question and returns its decoded arguments.
        ///
        /// ```swift
        /// let question = page.question.confirmDiscard()
        /// try page.invoke.newDocument()
        /// let action = try await question.asked()   // "new"
        /// ```
        ///
        /// - Parameter timeout: Maximum time to wait, in seconds.
        /// - Returns: The question's decoded arguments.
        /// - Throws: ``TestPageError`` if the question is not asked within `timeout`, if the test page has been
        ///   deallocated, or if the arguments cannot be decoded.
        @discardableResult
        public func asked(timeout: TimeInterval = 5) async throws -> Arguments {
            let deadline = TestTime.now + timeout
            while message == nil {
                guard let host else {
                    throw TestPageError("the test page of the question '\(name)' is gone")
                }
                guard await host.nextMessage(before: deadline) else {
                    throw TestPageError(
                        "\(windowName) didn't ask the question '\(name)' within \(TestTime.describe(timeout))"
                    )
                }
            }
            guard let host, let message else {
                throw TestPageError("the test page of the question '\(name)' is gone")
            }
            return try host.arguments(of: message, name: name, read: read)
        }

        /// Waits until the window asks this question and returns its decoded arguments.
        ///
        /// - Parameter timeout: Maximum time to wait.
        /// - Returns: The question's decoded arguments.
        /// - Throws: ``TestPageError`` if the question is not asked within `timeout`, if the test page has been
        ///   deallocated, or if the arguments cannot be decoded.
        @available(macOS 13, *)
        @discardableResult
        public func asked(timeout: Duration) async throws -> Arguments {
            try await asked(timeout: TestTime.seconds(timeout))
        }

        /// Sends `answer` to the window, fulfilling the `@Ask` method call.
        ///
        /// If the question has already ended (for example, because the page reloaded), the answer is ignored, matching
        /// runtime behaviour.
        ///
        /// - Parameters:
        ///   - answer: The response value, which must conform to `Encodable`.
        ///   - sourceLocation: The call site used if an issue is recorded (for example, if the question has not been
        ///     asked yet).
        public func answer(_ answer: Answer, sourceLocation: SourceLocation = #_sourceLocation) {
            guard let (host, id) = asked(for: "answered", at: sourceLocation) else {
                return
            }
            do {
                try host.send(answer, to: id, name: name)
            }
            catch {
                Issue.record(error, sourceLocation: sourceLocation)
            }
        }

        /// Fails the question with an error response.
        ///
        /// On the window side, the `@Ask` method throws `AskError.failed(type:message:)`, or `AskError.noAnswer` when
        /// `type` is `"NoAnswer"`.
        ///
        /// - Parameters:
        ///   - type: The error type name (for example, `"Busy"`).
        ///   - message: The error message.
        ///   - sourceLocation: The call site used if an issue is recorded because the question has not been asked yet.
        public func fail(type: String, message: String, sourceLocation: SourceLocation = #_sourceLocation) {
            guard let (host, id) = asked(for: "answered", at: sourceLocation) else {
                return
            }
            host.fail(id, type: type, message: message)
        }

        /// Immediately expires the question with `AskError.timeout`, without waiting for its real timer.
        ///
        /// Questions declared without a timeout (such as `@Ask(timeout: nil)`) never expire in the application; calling
        /// this method leaves the question pending and records a test issue.
        ///
        /// - Parameter sourceLocation: The call site used if an issue is recorded because the question cannot expire.
        public func expire(sourceLocation: SourceLocation = #_sourceLocation) {
            guard let (host, id) = asked(for: "expired", at: sourceLocation) else {
                return
            }
            host.expire(id, name: name, at: sourceLocation)
        }

        /// Returns the test page and the question's identifier, or records an issue saying that the question can't be
        /// `what` before the window asks it.
        private func asked(for what: String, at sourceLocation: SourceLocation) -> (any QuestionHost, Int)? {
            guard let host else {
                Issue.record(
                    "the question '\(name)' can't be \(what): its test page is gone",
                    sourceLocation: sourceLocation
                )
                return nil
            }
            guard let id else {
                Issue.record(
                    "the question '\(name)' can't be \(what): \(windowName) hasn't asked it yet; wait with asked()",
                    sourceLocation: sourceLocation
                )
                return nil
            }
            return (host, id)
        }
    }

    // MARK: - HeldQuestion

    /// A question that waits to be asked, which the test page gives the question when the window asks it.
    @MainActor
    protocol HeldQuestion: AnyObject {
        /// Gives the question its identifier and its `ask` message.
        func bind(id: Int, message: Data)
    }

    extension TestQuestion: HeldQuestion {
        /// Gives the question its identifier and its `ask` message.
        func bind(id: Int, message: Data) {
            self.id = id
            self.message = message
        }
    }

    // MARK: - QuestionHost

    /// The test page of a ``TestQuestion``, whatever the window's class.
    @MainActor
    protocol QuestionHost: AnyObject {
        /// Waits until the page receives a message, or until `deadline`, of `TestPage.now`.
        func nextMessage(before deadline: TimeInterval) async -> Bool
        /// Returns whether the question `id` still waits for its answer.
        func isPending(_ id: Int) -> Bool
        /// Answers the question `id` with `answer`.
        func send(_ answer: some Any, to id: Int, name: String) throws
        /// Answers the question `id` with an error.
        func fail(_ id: Int, type: String, message: String)
        /// Ends the question `id` with `AskError.timeout`, or records why it can't.
        func expire(_ id: Int, name: String, at sourceLocation: SourceLocation)
        /// Returns what `read` makes of the arguments of the question `message`.
        func arguments<Arguments>(
            of message: Data,
            name: String,
            read: (__TestPageAskArguments) throws -> Arguments
        ) throws -> Arguments
    }

    extension TestPage: QuestionHost {
    }
#endif
