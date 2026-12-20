#if DEBUG
    import Foundation
    import SwiftDuet
    import Testing

    // MARK: - TestPage

    /// A simulated web page connected to a window so you can test its `@Tell` properties, `@Invocable` methods and
    /// `@Ask` questions with `swift test`, without a screen or a webview.
    ///
    /// `TestPage` stands in for `be.js`: it sends `hello` to receive the window's initial state, invokes methods, and
    /// answers questions over the same JSON bridge used at runtime. Everything a test observes has been encoded,
    /// decoded and validated through the real bridge:
    ///
    /// ```swift
    /// import SwiftDuetTesting
    /// import Testing
    /// @testable import VendingMachineApp
    ///
    /// @MainActor @Test func buyingWithoutCreditFails() throws {
    ///     let machine = VendingMachine()
    ///     let page = try TestPage(for: machine)
    ///
    ///     #expect(try page.state.credit == 0)
    ///     #expect(throws: BeError(type: "PurchaseError", message: "notEnoughMoney")) {
    ///         try page.invoke.buy(.cola)
    ///     }
    /// }
    /// ```
    ///
    /// ### Typed members
    ///
    /// The properties and methods on ``state``, ``history``, ``invoke``, ``answer`` and ``question`` match your
    /// window's Swift names, parameter labels and types so the compiler type-checks every test. Add
    /// `SwiftDuetTestPagePlugin` to your test target to generate these extensions automatically from `@Exposed` windows
    /// in the test target and its local package dependencies:
    ///
    /// ```swift
    /// .testTarget(
    ///     name: "VendingMachineAppTests",
    ///     dependencies: [
    ///         "VendingMachineApp",
    ///         .product(name: "SwiftDuetTesting", package: "SwiftDuet"),
    ///     ],
    ///     plugins: [.plugin(name: "SwiftDuetTestPagePlugin", package: "SwiftDuet")]
    /// )
    /// ```
    ///
    /// ### Scope and error handling
    ///
    /// A `TestPage` connects only to an unattached window without `Desktop.shared`. Native UI operations such as
    /// `show()`, `close()` or dialogs require a real window and are outside the scope of `TestPage`.
    ///
    /// Once a `TestPage` is created, SwiftDuet programming errors (such as asking an `@Ask` question while no page is
    /// connected) are recorded as test failures via `Issue.record` instead of trapping the process, and SwiftDuet
    /// continues using its release-build fallback behaviour.
    ///
    /// > Note: `SwiftDuetTesting` is available only in debug builds (the default for `swift test`).
    @MainActor
    public final class TestPage<W: Window> {
        /// The window that the page is connected to.
        public let window: W

        /// The raw JSON messages sent by the window to the page, in the order they arrived.
        ///
        /// Messages follow the bridge protocol (for example, `{"t":"tell","values":{"credit":200}}` or
        /// `{"id":1,"ok":null}`). Because all outgoing messages share a single ordered channel, you can verify ordering
        /// guarantees—such as confirming that a state update arrived before an invocation's reply.
        public private(set) var messages: [String] = []

        /// The connection to the window, until ``disconnect()``.
        private var connection: TestingConnection?
        /// Writes and reads the messages' JSON.
        private let coding = MessageCoding()
        /// The `tell` messages received, in order.
        private var tells: [Data] = []
        /// The positions in ``tells`` of the messages that carried each property, by its JavaScript name.
        private var tellPositions: [String: [Int]] = [:]
        /// The replies to invocations that haven't been read yet, by invocation.
        private var replies: [Int: Data] = [:]
        /// The identifier of the next invocation, which the page chooses.
        private var nextInvocationID = 1
        /// What answers each question, by its JavaScript name.
        private var handlers: [String: Handler] = [:]
        /// The questions that wait to be asked, to be held for the test, by JavaScript name, oldest first.
        private var holds: [String: [any HeldQuestion]] = [:]
        /// The questions that the page has received and not answered yet.
        private var received: [Int: ReceivedQuestion] = [:]
        /// Those waiting for the next message, by an identifier of their own.
        private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]
        /// The identifier of the next waiter.
        private var nextWaiterID = 1

        /// Answers a question: given its identifier and message, it sends the answer.
        typealias Handler = @MainActor (Int, Data) async -> Void

        /// A question that the page received.
        private struct ReceivedQuestion {
            /// The question's JavaScript name.
            let name: String
            /// Its arguments, in JSON.
            let arguments: String
        }

        /// Connects a simulated page to `window`, sends `hello`, and receives its initial `@Tell` state.
        ///
        /// The window must not be attached to `Desktop.shared`. Only one `TestPage` can be connected to a window at a
        /// time; creating a second one disconnects the first.
        ///
        /// - Parameter window: The unattached window to test.
        /// - Throws: ``TestPageError`` if `window` is already attached, or if its page is a `WebSitePage` (which does
        ///   not communicate over the bridge).
        public init(for window: W) throws {
            guard !window.isAttached else {
                throw TestPageError(
                    "\(W.self) is attached; a test page connects to a window that isn't, in the place of its page"
                )
            }
            guard !(window.page is WebSitePage) else {
                throw TestPageError("the page of \(W.self) is a web site's, which doesn't talk to the window")
            }
            self.window = window
            reportProgrammingErrors()
            connection = TestingConnection(window: window) { [weak self] message in
                self?.receive(message)
            }
            connection?.receive(#"{"t":"hello"}"#)
        }

        // MARK: Groups

        /// The latest value received by the page for each of the window's `@Tell` properties.
        ///
        /// ```swift
        /// #expect(try page.state.credit == 200)
        /// ```
        public var state: State {
            State(__testPage: self)
        }

        /// The full sequence of values received by the page for each `@Tell` property, in order.
        ///
        /// ```swift
        /// #expect(try page.history.credit == [0, 100, 200])
        /// ```
        public var history: History {
            History(__testPage: self)
        }

        /// The window's `@Invocable` methods, invoked synchronously through the bridge.
        ///
        /// ```swift
        /// try page.invoke.insert(coin: 100)
        /// ```
        public var invoke: Invocations {
            Invocations(__testPage: self)
        }

        /// Automatic handlers for the window's `@Ask` questions, analogous to `be.answer` in JavaScript.
        ///
        /// ```swift
        /// page.answer.wantsReceipt { true }
        /// ```
        public var answer: Answers {
            Answers(__testPage: self)
        }

        /// Manually controlled `@Ask` questions that the test holds and resolves on demand.
        ///
        /// ```swift
        /// let question = page.question.wantsReceipt()
        /// ```
        public var question: Questions {
            Questions(__testPage: self)
        }

        // MARK: Page's life

        /// Whether this test page is still connected to the window.
        ///
        /// Becomes `false` after calling ``disconnect()`` or creating another ``TestPage`` for the same window.
        public var isConnected: Bool {
            connection?.isConnected ?? false
        }

        /// Simulates a page reload.
        ///
        /// Any in-flight `@Ask` questions fail with `AskError.cancelled`, questions asked during the reload are queued
        /// until the reloaded page says `hello`, and the window re-sends its full `@Tell` state. Handlers registered on
        /// ``answer`` remain active, mirroring how a reloaded page's script would re-register them.
        ///
        /// - Parameter sourceLocation: The call site used if an issue is recorded because the page is disconnected.
        public func reload(sourceLocation: SourceLocation = #_sourceLocation) {
            guard let connection = connected(for: "reload the page", at: sourceLocation) else {
                return
            }
            connection.navigationStarted()
            connection.receive(#"{"t":"hello"}"#)
        }

        /// Simulates a navigation that fails to load.
        ///
        /// In-flight `@Ask` questions fail with `AskError.cancelled`, and the current page remains connected and
        /// receives the window's full `@Tell` state again.
        ///
        /// - Parameter sourceLocation: The call site used if an issue is recorded because the page is disconnected.
        public func failNavigation(sourceLocation: SourceLocation = #_sourceLocation) {
            guard let connection = connected(for: "fail a navigation", at: sourceLocation) else {
                return
            }
            connection.navigationStarted()
            connection.navigationFailed()
        }

        /// Disconnects the test page from the window, simulating window closure.
        ///
        /// Any pending `@Ask` questions fail with `AskError.cancelled`, and subsequent questions fail because no page
        /// is connected. Previously received data remains readable through ``state``, ``history`` and ``messages``.
        public func disconnect() {
            connection?.disconnect()
            connection = nil
        }

        // MARK: Waiting

        /// Waits until `condition` returns `true` for the page's current ``state``.
        ///
        /// Use this to await state changes produced asynchronously by the window (for example, inside a `Task`). The
        /// condition is evaluated immediately and re-evaluated each time a message arrives from the window.
        ///
        /// ```swift
        /// try page.invoke.buy(.cola)
        /// try await page.wait { try $0.dispensed == [.cola] }
        /// ```
        ///
        /// - Parameters:
        ///   - timeout: Maximum time to wait, in seconds.
        ///   - condition: A predicate evaluated against ``state``.
        /// - Throws: ``TestPageError`` if `timeout` elapses before `condition` returns `true`, or any error thrown by
        ///   `condition`.
        public func wait(timeout: TimeInterval = 5, until condition: (State) throws -> Bool) async throws {
            let deadline = TestTime.now + timeout
            while try !condition(state) {
                guard await nextMessage(before: deadline) else {
                    throw TestPageError("the condition wasn't met within \(TestTime.describe(timeout))")
                }
            }
        }

        /// Waits until `condition` returns `true` for the page's current ``state``.
        ///
        /// ```swift
        /// try await page.wait(timeout: .seconds(1)) { try $0.dispensed == [.cola] }
        /// ```
        ///
        /// - Parameters:
        ///   - timeout: Maximum time to wait.
        ///   - condition: A predicate evaluated against ``state``.
        /// - Throws: ``TestPageError`` if `timeout` elapses before `condition` returns `true`, or any error thrown by
        ///   `condition`.
        @available(macOS 13, *)
        public func wait(timeout: Duration, until condition: (State) throws -> Bool) async throws {
            try await wait(timeout: TestTime.seconds(timeout), until: condition)
        }

        // MARK: Questions

        /// A summary of an `@Ask` question that the page has received and not yet answered.
        public struct PendingQuestion: Hashable, Sendable {
            /// The question's JavaScript name (for example, `wantsReceipt`).
            public let name: String
            /// The question's arguments serialised as a JSON object with sorted keys (for example, `{"soda":"cola"}`).
            public let arguments: String

            /// Creates a pending-question descriptor for comparison with ``TestPage/pendingQuestions``.
            ///
            /// - Parameters:
            ///   - name: The question's JavaScript name.
            ///   - arguments: The arguments as a JSON object string with sorted keys (for example,
            ///     `{"limit":2,"soda":"cola"}`).
            public init(name: String, arguments: String) {
                self.name = name
                self.arguments = arguments
            }
        }

        /// All `@Ask` questions currently awaiting an answer from the page, in the order they were asked.
        ///
        /// Includes both questions held via ``question`` and questions currently being processed by an async
        /// ``answer`` handler.
        public var pendingQuestions: [PendingQuestion] {
            pendingIDs.compactMap { id in
                received[id].map { PendingQuestion(name: $0.name, arguments: $0.arguments) }
            }
        }

        /// Immediately expires all pending `@Ask` questions with `AskError.timeout`, without waiting for their real
        /// timers.
        ///
        /// Questions declared without a timeout (such as `@Ask(timeout: nil)`) never expire in the application; calling
        /// this method leaves them pending and records a test issue.
        ///
        /// - Parameter sourceLocation: The call site used for any recorded issues.
        public func expireAll(sourceLocation: SourceLocation = #_sourceLocation) {
            for id in pendingIDs {
                expire(id, name: received[id]?.name ?? "", at: sourceLocation)
            }
        }

        /// The identifiers of the questions that wait for the page's answer, in order.
        private var pendingIDs: [Int] {
            received.keys.sorted().filter { connection?.isPending($0) ?? false }
        }

        // MARK: Receiving

        /// Handles a message from the window.
        private func receive(_ text: String) {
            messages.append(text)
            let data = Data(text.utf8)
            do {
                let envelope = try JSONDecoder().decode(Envelope.self, from: data)
                switch envelope.type {
                case "tell":
                    tells.append(data)
                    for name in envelope.names {
                        tellPositions[name, default: []].append(tells.count - 1)
                    }
                case "ask":
                    if let id = envelope.id, let name = envelope.name {
                        asked(id, name: name, message: data)
                    }
                case nil:
                    if let id = envelope.id {
                        replies[id] = data
                    }
                default:
                    Issue.record("the test page doesn't know the message that \(W.self) sent: \(text)")
                }
            }
            catch {
                Issue.record("the test page can't read the message that \(W.self) sent: \(text)")
            }
            notifyWaiters()
        }

        /// Handles the question `id`: holds it for the test, answers it with its handler, or answers that nothing
        /// answers it, as `be.js` does.
        private func asked(_ id: Int, name: String, message: Data) {
            received[id] = ReceivedQuestion(name: name, arguments: Self.arguments(in: message))
            if var waiting = holds[name], !waiting.isEmpty {
                let held = waiting.removeFirst()
                holds[name] = waiting.isEmpty ? nil : waiting
                held.bind(id: id, message: message)
            }
            else if let handler = handlers[name] {
                Task {
                    await handler(id, message)
                }
            }
            else {
                fail(id, type: "NoAnswer", message: "no handler answers \"\(name)\"")
            }
        }

        // MARK: Waiting for messages

        /// Waits until the page receives a message, or until `deadline`, of `TestTime.now`.
        ///
        /// - Returns: `true` if a message arrived, `false` if the time ran out.
        func nextMessage(before deadline: TimeInterval) async -> Bool {
            let remaining = deadline - TestTime.now
            guard remaining > 0 else {
                return false
            }
            let id = nextWaiterID
            nextWaiterID += 1
            let timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(min(remaining, 1e9) * 1e9))
                self?.resumeWaiter(id, arrived: false)
            }
            defer { timer.cancel() }
            return await withCheckedContinuation { continuation in
                waiters[id] = continuation
            }
        }

        /// Resumes the waiter `id`, if it still waits.
        private func resumeWaiter(_ id: Int, arrived: Bool) {
            waiters.removeValue(forKey: id)?.resume(returning: arrived)
        }

        /// Resumes every waiter, after a message.
        private func notifyWaiters() {
            let current = waiters
            waiters = [:]
            for continuation in current.values {
                continuation.resume(returning: true)
            }
        }

        // MARK: For the generated code

        /// Returns the value of the `@Tell` property `name` that the page last received.
        func value<Value>(_ name: String) throws -> Value {
            guard let position = tellPositions[name]?.last else {
                throw TestPageError("the page hasn't received the @Tell property '\(name)' of \(W.self)")
            }
            return try coding.decode(Value.self, at: ["values", name], in: tells[position], subject: "'\(name)'")
        }

        /// Returns every value of the `@Tell` property `name` that the page received, in order.
        func values<Value>(_ name: String) throws -> [Value] {
            try (tellPositions[name] ?? []).map { position in
                try coding.decode(Value.self, at: ["values", name], in: tells[position], subject: "'\(name)'")
            }
        }

        /// Invokes the `@Invocable` method `name` with `arguments`, and returns its reply.
        ///
        /// - Throws: ``BeError`` if the method threw or the invocation broke the protocol, ``TestPageError`` if it
        /// couldn't be made.
        func invoke(_ name: String, _ arguments: [__TestPageArgument]) throws -> Data {
            guard let connection, connection.isConnected else {
                throw TestPageError("the test page can't invoke '\(name)': it isn't connected to \(W.self) any more")
            }
            var members: [String] = []
            for argument in arguments {
                try members.append(TestingJSON.string(argument.key) + ":" + argument.encode(coding, name))
            }
            let id = nextInvocationID
            nextInvocationID += 1
            connection.receive(
                #"{"t":"invoke","id":\#(id),"name":"# + TestingJSON.string(name) + #","args":{"#
                    + members.joined(separator: ",") + "}}"
            )
            guard let reply = replies.removeValue(forKey: id) else {
                throw TestPageError("\(W.self) didn't reply to the invocation of '\(name)'")
            }
            if let error = try? coding.decode(ErrorFields.self, at: ["error"], in: reply, subject: "the error") {
                throw BeError(type: error.type, message: error.message)
            }
            return reply
        }

        /// Invokes the `@Invocable` method `name` with `arguments`, and returns what it returned.
        func invoke<Result>(_ name: String, _ arguments: [__TestPageArgument], as _: Result.Type) throws -> Result {
            let reply = try invoke(name, arguments)
            return try coding.decode(Result.self, at: ["ok"], in: reply, subject: "the value that '\(name)' returned")
        }

        /// No longer answers the question `name`.
        func removeHandler(_ name: String) {
            handlers[name] = nil
        }

        /// Answers the question `name` with `handler`, from now on.
        func setHandler<Arguments, Answer>(
            _ name: String,
            read: @escaping (__TestPageAskArguments) throws -> Arguments,
            handler: @escaping @MainActor (Arguments) async throws -> Answer
        ) {
            handlers[name] = { [weak self] id, message in
                guard let self else {
                    return
                }
                let arguments: Arguments
                do {
                    arguments = try coding.arguments(of: message, name: name, read: read)
                }
                catch {
                    Issue.record(error)
                    fail(id, type: "TestPageError", message: "\(error)")
                    return
                }
                let answer: Answer
                do {
                    answer = try await handler(arguments)
                }
                catch {
                    let (type, message) = Self.describe(error)
                    fail(id, type: type, message: message)
                    return
                }
                do {
                    try send(answer, to: id, name: name)
                }
                catch {
                    Issue.record(error)
                    fail(id, type: "TestPageError", message: "\(error)")
                }
            }
        }

        /// Returns a question that holds, for the test, the next question `name` that the window asks.
        func hold<Arguments, Answer>(
            _ name: String,
            read: @escaping (__TestPageAskArguments) throws -> Arguments
        ) -> TestQuestion<Arguments, Answer> {
            let question = TestQuestion<Arguments, Answer>(name: name, windowName: "\(W.self)", host: self, read: read)
            holds[name, default: []].append(question)
            return question
        }

        // MARK: Answering

        /// Answers the question `id` with `answer`, of the `@Ask` method's type.
        func send(_ answer: some Any, to id: Int, name: String) throws {
            let json = try coding.encode(answer, subject: "the answer to '\(name)'")
            reply(to: id, #"{"t":"answer","id":\#(id),"ok":"# + json + "}")
        }

        /// Answers the question `id` with an error, which the `@Ask` method throws as `AskError.failed(type:message:)`,
        /// or as `AskError.noAnswer` if the type is `NoAnswer`.
        func fail(_ id: Int, type: String, message: String) {
            reply(
                to: id,
                #"{"t":"answer","id":\#(id),"error":{"type":"# + TestingJSON.string(type) + #","message":"#
                    + TestingJSON.string(message) + "}}"
            )
        }

        /// Sends the answer `message` to the question `id`, if the page is still connected.
        private func reply(to id: Int, _ message: String) {
            received[id] = nil
            if let connection, connection.isConnected {
                connection.receive(message)
            }
        }

        /// Ends the question `id`, of JavaScript name `name`, with `AskError.timeout`, or records why it can't.
        func expire(_ id: Int, name: String, at sourceLocation: SourceLocation) {
            guard let connection = connected(for: "make the question '\(name)' expire", at: sourceLocation) else {
                return
            }
            switch connection.expire(id) {
            case .expired:
                received[id] = nil
            case .noTimeLimit:
                Issue.record(
                    "the question '\(name)' has no time limit, so it never expires in the application",
                    sourceLocation: sourceLocation
                )
            case .notPending:
                received[id] = nil
                Issue.record(
                    "the question '\(name)' can't expire: it doesn't wait for an answer any more",
                    sourceLocation: sourceLocation
                )
            }
        }

        /// Returns whether the question `id` still waits for its answer.
        func isPending(_ id: Int) -> Bool {
            connection?.isPending(id) ?? false
        }

        /// Returns what `read` makes of the arguments of the question `message`.
        func arguments<Arguments>(
            of message: Data,
            name: String,
            read: (__TestPageAskArguments) throws -> Arguments
        ) throws -> Arguments {
            try coding.arguments(of: message, name: name, read: read)
        }

        // MARK: Support

        /// Returns the connection, or records an issue saying that the page can't `action` without one.
        private func connected(for action: String, at sourceLocation: SourceLocation) -> TestingConnection? {
            guard let connection, connection.isConnected else {
                Issue.record(
                    "the test page can't \(action): it isn't connected to \(W.self) any more",
                    sourceLocation: sourceLocation
                )
                return nil
            }
            return connection
        }

        /// Returns the arguments of the `ask` message `data`, a JSON object, or `{}` if it can't read them.
        private static func arguments(in data: Data) -> String {
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arguments = message["args"],
                  let json = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]) else {
                return "{}"
            }
            return String(decoding: json, as: UTF8.self)
        }

        /// Returns the type and the message with which `error`, thrown by a handler, answers a question.
        static func describe(_ error: any Error) -> (type: String, message: String) {
            if let error = error as? BeError {
                return (error.type, error.message)
            }
            return TestingJSON.describe(thrown: error)
        }
    }

    // MARK: - Envelope

    /// What a message from the window is: its type, identifier and name, and the properties of a `tell`.
    private struct Envelope: Decodable {
        /// The message's `t`, or `nil` for the reply to an invocation.
        let type: String?
        /// Its `id`.
        let id: Int?
        /// Its `name`.
        let name: String?
        /// The JavaScript names of the properties that a `tell` carries.
        let names: [String]

        /// Reads the message's envelope.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: StringKey.self)
            type = try container.decodeIfPresent(String.self, forKey: StringKey("t"))
            id = try container.decodeIfPresent(Int.self, forKey: StringKey("id"))
            name = try container.decodeIfPresent(String.self, forKey: StringKey("name"))
            names = container.contains(StringKey("values"))
                ? try container.nestedContainer(keyedBy: StringKey.self, forKey: StringKey("values")).allKeys
                .map(\.stringValue)
                : []
        }
    }

    // MARK: - ErrorFields

    /// The error of a reply: `{"type":"…","message":"…"}`.
    private struct ErrorFields: Decodable {
        let type: String
        let message: String
    }

    // MARK: - Programming errors

    /// Makes SwiftDuet record its programming errors as issues of the test that causes them, and handle them as in
    /// release builds, instead of stopping every test.
    @MainActor
    private func reportProgrammingErrors() {
        ProgrammingErrors.reporter = { message in
            Issue.record(Comment(rawValue: "SwiftDuet: programming error: \(message)"))
        }
    }
#else
    #warning("SwiftDuetTesting works only in debug builds, which swift test makes unless told otherwise")
#endif
