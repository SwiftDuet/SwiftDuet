import Foundation

// MARK: - Bridge

/// The backend side of the message protocol of one window (section 5.7 of the design).
///
/// It does not depend on the webview: it receives JSON text and sends JSON text through `send`, in order.
@MainActor
final class Bridge {
    /// The page's answer to a question.
    ///
    /// It goes from `receive(_:)` to the task that asked, both on the main actor, so its value never leaves it.
    private struct Answer: @unchecked Sendable {
        /// The answer's value, or the error of decoding it as the type that the question expects.
        let value: Result<Any, any Error>
        /// The `answer` message, for error messages.
        let message: String
    }

    /// A question asked with `ask`, waiting to be sent to the page or for its answer.
    private struct Question {
        /// The `ask` message.
        let message: String
        /// Whether the message was sent to the current page. A question that wasn't is sent after the next `hello`.
        var isSent = false
        /// Resumes the task that asked, with the page's answer or an error.
        let continuation: CheckedContinuation<Result<Answer, AskError>, Never>
        /// Ends the question with `.timeout` when the time limit expires.
        var timeout: Task<Void, Never>?
    }

    /// The window whose page this bridge talks to.
    private weak var window: Window?
    /// The window's table of `@Tell` properties and `@Invocable` methods.
    private let exposure: Exposure
    /// Sends a message to the page, in order.
    private let send: (String) -> Void
    /// Encodes the JSON sent to the page.
    private let encoder = JSON.makeEncoder()
    /// Decodes the JSON received from the page, with `contents` in its `userInfo`.
    private let decoder = JSON.makeDecoder()
    /// How the messages' arguments and answers are decoded.
    private let contents: MessageContents
    /// The window's class name, for error messages.
    private let windowName: String
    /// The questions not yet answered, by identifier.
    private var questions: [Int: Question] = [:]
    /// The identifier of the next question. Questions have their own sequence, separate from invocations'.
    private var nextQuestionID = 1
    /// Whether the page has said `hello`. Until then, `tell` messages are not sent: the reply to `hello` carries all
    /// state.
    private(set) var isReady = false
    /// Whether the page was ready before the current navigation started, so a failed navigation can restore it.
    private var wasReadyBeforeNavigation = false

    /// Creates the bridge of `window`, which sends its messages to the page through `send`, in order.
    init(window: Window, send: @escaping (String) -> Void) {
        self.window = window
        exposure = .of(type(of: window))
        contents = MessageContents(invocables: exposure.invocables)
        decoder.userInfo[MessageContents.key] = contents
        self.send = send
        windowName = String(describing: type(of: window))
    }

    // MARK: Page lifecycle

    /// A new page started loading in the main frame. It will say `hello` when its runtime starts.
    ///
    /// Questions already sent to the previous page are cancelled; questions not yet sent wait for the new page.
    func navigationStarted() {
        wasReadyBeforeNavigation = wasReadyBeforeNavigation || isReady
        isReady = false
        for (id, question) in questions where question.isSent {
            finish(id, with: .failure(.cancelled))
        }
    }

    /// The bridge is no longer used, because the window closed or its page changed: every question is cancelled.
    func close() {
        isReady = false
        for id in questions.keys {
            finish(id, with: .failure(.cancelled))
        }
    }

    /// The navigation failed before replacing the page, so the previous page is still there. It may have missed changes
    /// in the meantime, so all state is sent again.
    func navigationFailed() {
        guard wasReadyBeforeNavigation else {
            return
        }
        wasReadyBeforeNavigation = false
        isReady = true
        sendAllState()
        sendWaitingQuestions()
    }

    // MARK: Swift → JavaScript

    /// Sends the new value of a `@Tell` property.
    func tell(name: String, property: String, value: some Encodable) {
        guard isReady,
              let json = JSON.encode(value, with: encoder, subject: "property '\(property)' of \(windowName)") else {
            return
        }
        send(#"{"t":"tell","values":{"# + JSON.string(name, with: encoder) + ":" + json + "}}")
    }

    /// Sends a `tell` message with the value of every `@Tell` property.
    private func sendAllState() {
        guard let window else {
            return
        }
        var values: [String] = []
        for tell in exposure.tells {
            let subject = "property '\(tell.property)' of \(tell.owner)"
            if let json = JSON.encode(tell.value(window), with: encoder, subject: subject) {
                values.append(JSON.string(tell.name, with: encoder) + ":" + json)
            }
        }
        send(#"{"t":"tell","values":{"# + values.joined(separator: ",") + "}}")
    }

    /// Asks the page a question and waits for the answer (section 5.10 of the design).
    ///
    /// If the page hasn't said `hello` yet, the question waits for it, within the time limit, in seconds.
    func ask<Value: Decodable>(
        _ name: String,
        arguments: some Encodable,
        as type: Value.Type,
        timeout: TimeInterval?
    ) async throws(AskError) -> Value {
        let question = "the question '\(name)' to \(windowName)"
        guard let json = JSON.encode(arguments, with: encoder, subject: "the arguments of \(question)") else {
            throw .protocolError("the arguments of \(question) cannot be represented in JSON")
        }
        guard json.hasPrefix("{") else {
            let problem = "the arguments of \(question) must be an object with names, such as "
                + "[\"video\": \"intro\"], but they are \(json)"
            programmingError(problem)
            throw .protocolError(problem)
        }
        guard !Task.isCancelled else {
            throw .cancelled
        }

        let id = nextQuestionID
        nextQuestionID += 1
        let message = #"{"t":"ask","id":\#(id),"name":"# + JSON.string(name, with: encoder) + #","args":"# + json + "}"
        contents.answers[id] = { try $0.decode(Value.self, forKey: StringKey("ok")) }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                start(id, Question(message: message, continuation: continuation), timeout: timeout)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(id, with: .failure(.cancelled))
            }
        }

        let answer = try result.get()
        do {
            return try answer.value.get() as! Value
        }
        catch {
            let problem = "the answer to \(question) is not a \(Value.self): \(ErrorText.describe(error)). "
                + "JSON received: \(answer.message)"
            programmingError(problem)
            throw .protocolError(problem)
        }
    }

    /// Keeps a new question, starts its time limit, in seconds, and sends it if the page is ready.
    ///
    /// A time limit that isn't finite, such as `.infinity`, is no limit, as `nil` is. The question is kept before it's
    /// sent, so that an answer, a navigation or the bridge's closing that sending brings about at once finds it.
    private func start(_ id: Int, _ question: Question, timeout: TimeInterval?) {
        var question = question
        if let timeout, timeout.isFinite {
            // Up to about 31 years, so that the nanoseconds fit.
            let nanoseconds = UInt64(min(max(timeout, 0), 1e9) * 1e9)
            question.timeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                if !Task.isCancelled {
                    self?.finish(id, with: .failure(.timeout))
                }
            }
        }
        question.isSent = isReady
        questions[id] = question
        if question.isSent {
            send(question.message)
        }
    }

    /// Sends the questions that were waiting for the page to be ready, in the order they were asked.
    private func sendWaitingQuestions() {
        for id in questions.keys.sorted() where questions[id]?.isSent == false {
            questions[id]?.isSent = true
            if let message = questions[id]?.message {
                send(message)
            }
        }
    }

    /// Ends the question `id`, if it's still waiting, and resumes the task that asked.
    private func finish(_ id: Int, with result: Result<Answer, AskError>) {
        guard let question = questions.removeValue(forKey: id) else {
            return
        }
        contents.answers[id] = nil
        question.timeout?.cancel()
        question.continuation.resume(returning: result)
    }

    /// Resolves the invocation `id` with the given JSON value.
    private func reply(_ id: Int, result json: String) {
        send(#"{"id":\#(id),"ok":\#(json)}"#)
    }

    /// Rejects the invocation `id` with a `BeError` of the given type and message.
    private func reply(_ id: Int, errorType type: String, message: String) {
        let error = #"{"type":"# + JSON.string(type, with: encoder) + #","message":"#
            + JSON.string(message, with: encoder) + "}"
        send(#"{"id":\#(id),"error":\#(error)}"#)
    }

    // MARK: JavaScript → Swift

    /// Handles a message from the page, which is decoded in one pass, with its arguments or its answer.
    func receive(_ text: String) {
        let data = Data(text.utf8)
        let message: IncomingMessage
        do {
            message = try decoder.decode(IncomingMessage.self, from: data)
        }
        catch {
            let probe = try? decoder.decode(MessageProbe.self, from: data)
            let problem = "invalid message: \(ErrorText.describe(error, inArguments: false)). JSON received: \(text)"
            if probe?.type == "answer" {
                // An answer never gets a reply: its identifier is a question's, not an invocation's.
                programmingError("\(windowName): \(problem)")
                if let id = probe?.id {
                    finish(id, with: .failure(.protocolError(problem)))
                }
            }
            else {
                fail(probe?.id, problem)
            }
            return
        }
        switch message {
        case .hello:
            wasReadyBeforeNavigation = false
            isReady = true
            sendAllState()
            sendWaitingQuestions()
        case let .invoke(id, name, keys, arguments):
            invoke(id: id, name: name, keys: keys, arguments: arguments, text: text)
        case let .answer(id, value?):
            finish(id, with: .success(Answer(value: value, message: text)))
        case .answer(_, nil):
            // The question already ended.
            break
        case let .failedAnswer(id, type, message):
            finish(id, with: .failure(type == "NoAnswer" ? .noAnswer : .failed(type: type, message: message)))
        case let .drag(clicks):
            window?.dragRegionPressed(clicks: clicks)
        }
    }

    /// Handles a message that is not JSON text, for example an object passed to `postMessage` directly.
    func receiveInvalidBody(_ body: String) {
        fail(nil, "messages must be JSON text, made with JSON.stringify; received: \(body)")
    }

    /// Checks an invocation, calls the method, and replies.
    ///
    /// `arguments` are the decoded arguments, or the error of decoding them; `nil` if there is no method `name`.
    private func invoke(id: Int, name: String, keys: [String], arguments: Result<Any, any Error>?, text: String) {
        guard let window else {
            return
        }
        guard let invocable = exposure.invocables[name], let arguments else {
            fail(id, "unknown method '\(name)'. JSON received: \(text)")
            return
        }
        let method = "method '\(invocable.method)'"
            + (invocable.owner == windowName ? "" : " (declared in \(invocable.owner))")
        let unexpected = keys.filter { !invocable.keys.contains($0) }.sorted()
        guard unexpected.isEmpty else {
            let list = unexpected.map { "'\($0)'" }.joined(separator: ", ")
            fail(id, "\(method): unexpected argument(s) \(list). JSON received: \(text)")
            return
        }

        let values: Any
        do {
            values = try arguments.get()
        }
        catch {
            // A programming error in the frontend.
            fail(id, "\(method): \(ErrorText.describe(error, inArguments: true)). JSON received: \(text)")
            return
        }
        let result: any Encodable
        do {
            result = try invocable.call(window, values)
        }
        catch {
            // A business error, which rejects the `Promise`.
            let (type, message) = ErrorText.describe(thrown: error)
            reply(id, errorType: type, message: message)
            return
        }

        guard let json = JSON.encode(result, with: encoder, subject: "the value returned by \(method)") else {
            reply(
                id,
                errorType: "ProtocolError",
                message: "the value returned by \(method) cannot be represented in JSON"
            )
            return
        }
        reply(id, result: json)
    }

    /// Reports a programming error in a message. In release builds, an invocation gets a `ProtocolError` reply, so that
    /// its `Promise` does not hang; a message without an `id` is discarded.
    private func fail(_ id: Int?, _ message: String) {
        programmingError("\(windowName): \(message)")
        if let id {
            reply(id, errorType: "ProtocolError", message: message)
        }
    }
}

// MARK: - MessageContents

/// How to decode the parts of a message whose type depends on the rest of it: the arguments of an invocation, by
/// method, and the value of an answer, by question.
///
/// It's in the decoder's `userInfo`, where `IncomingMessage` finds it, so that a message is decoded in one pass:
/// decoding first only its type and name would read all its text twice, which is slow when it has megabytes.
///
/// `userInfo` takes only `Sendable` values. This one is never shared: the decoder belongs to a bridge, which decodes
/// on the main actor.
private final class MessageContents: @unchecked Sendable {
    /// The key in `userInfo`.
    static let key = CodingUserInfoKey(rawValue: "SwiftDuet.MessageContents")!

    /// The window's `@Invocable` methods, by JavaScript name.
    let invocables: [String: __SwiftDuetRegistry.Invocable]
    /// What decodes the answer in a message, for each question that waits for one, by identifier.
    var answers: [Int: (KeyedDecodingContainer<StringKey>) throws -> Any] = [:]

    /// Creates the contents of the messages to a window with the given methods, with no questions.
    init(invocables: [String: __SwiftDuetRegistry.Invocable]) {
        self.invocables = invocables
    }
}

// MARK: - IncomingMessage

/// A message from JavaScript: `{"t":"hello"}`, `{"t":"invoke","id":7,"name":"click","args":{…}}`,
/// `{"t":"answer","id":3,"ok":…}`, or `{"t":"drag","clicks":1}`.
///
/// The decoder must have a `MessageContents` in its `userInfo`.
private enum IncomingMessage: Decodable {
    case hello
    /// `arguments` are the decoded arguments, or the error of decoding them; `nil` if there is no method `name`.
    case invoke(id: Int, name: String, argumentKeys: [String], arguments: Result<Any, any Error>?)
    /// The value that answers a question, or the error of decoding it; `nil` if no question `id` waits for an answer.
    case answer(id: Int, value: Result<Any, any Error>?)
    /// The question's handler failed, with the JavaScript error's name and message.
    case failedAnswer(id: Int, type: String, message: String)
    /// The user pressed a drag region of the page, with the given number of clicks.
    case drag(clicks: Int)

    /// Decodes a message, refusing unknown types and unexpected keys.
    init(from decoder: any Decoder) throws {
        let contents = decoder.userInfo[MessageContents.key] as! MessageContents
        let container = try decoder.container(keyedBy: StringKey.self)
        let type = try container.decode(String.self, forKey: StringKey("t"))
        switch type {
        case "hello":
            try Self.checkKeys(of: container, allowed: ["t"])
            self = .hello
        case "invoke":
            try Self.checkKeys(of: container, allowed: ["t", "id", "name", "args"])
            let id = try container.decode(Int.self, forKey: StringKey("id"))
            let name = try container.decode(String.self, forKey: StringKey("name"))
            let keys = try container.nestedContainer(keyedBy: StringKey.self, forKey: StringKey("args")).allKeys
            let arguments = contents.invocables[name].map { invocable in
                Result { try invocable.arguments(container) }
            }
            self = .invoke(id: id, name: name, argumentKeys: keys.map(\.stringValue), arguments: arguments)
        case "answer":
            try Self.checkKeys(of: container, allowed: ["t", "id", "ok", "error"])
            let id = try container.decode(Int.self, forKey: StringKey("id"))
            let hasValue = container.contains(StringKey("ok"))
            let hasError = container.contains(StringKey("error"))
            guard hasValue != hasError else {
                throw DecodingError.dataCorruptedError(
                    forKey: StringKey("id"),
                    in: container,
                    debugDescription: "An answer needs either 'ok' or 'error'."
                )
            }
            if hasError {
                let error = try container.nestedContainer(keyedBy: StringKey.self, forKey: StringKey("error"))
                try Self.checkKeys(of: error, allowed: ["type", "message"])
                self = try .failedAnswer(
                    id: id,
                    type: error.decode(String.self, forKey: StringKey("type")),
                    message: error.decode(String.self, forKey: StringKey("message"))
                )
            }
            else {
                let value = contents.answers[id].map { decode in
                    Result { try decode(container) }
                }
                self = .answer(id: id, value: value)
            }
        case "drag":
            try Self.checkKeys(of: container, allowed: ["t", "clicks"])
            self = try .drag(clicks: container.decode(Int.self, forKey: StringKey("clicks")))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: StringKey("t"),
                in: container,
                debugDescription: "Unknown message type '\(type)'."
            )
        }
    }

    /// Throws if the container has a key that isn't in `allowed`.
    private static func checkKeys(
        of container: KeyedDecodingContainer<StringKey>,
        allowed: Set<String>
    ) throws {
        if let key = container.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: container,
                debugDescription: "Unexpected key '\(key.stringValue)'."
            )
        }
    }
}

/// Reads what it can of an invalid message: its type and `id`, to reply or to end its question.
private struct MessageProbe: Decodable {
    /// The message's type, if it's a string.
    let type: String?
    /// The message's identifier, if it's an integer.
    let id: Int?

    /// Reads each field on its own, so a wrong one doesn't hide the other.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: StringKey.self)
        type = try? container.decode(String.self, forKey: StringKey("t"))
        id = try? container.decode(Int.self, forKey: StringKey("id"))
    }
}

// MARK: - ErrorText

enum ErrorText {
    /// A readable description of a decoding error.
    ///
    /// - Parameter inArguments: Whether the error is in the `args` of an invocation, so that paths name the argument.
    static func describe(_ error: any Error, inArguments: Bool = false) -> String {
        if case let EncodingError.invalidValue(_, context) = error {
            let path = CodingPath.describe(context.codingPath)
            return (path.isEmpty ? "" : "at '\(path)', ") + context.debugDescription
        }
        guard let error = error as? DecodingError else {
            return .init(describing: error)
        }
        /// The place of the error, such as "argument 'point.x': ".
        func at(_ path: [any CodingKey]) -> String {
            let text = CodingPath.describe(inArguments ? Array(path.dropFirst()) : path)
            if text.isEmpty {
                return ""
            }
            return inArguments ? "argument '\(text)': " : "'\(text)': "
        }
        /// `text` without its final full stop, so it can go in the middle of a message.
        func sentence(_ text: String) -> String {
            text.hasSuffix(".") ? String(text.dropLast()) : text
        }
        switch error {
        case let .keyNotFound(key, context):
            if inArguments, context.codingPath.count == 1 {
                return "missing argument '\(key.stringValue)'"
            }
            return at(context.codingPath) + "missing key '\(key.stringValue)'"
        case let .typeMismatch(_, context):
            return at(context.codingPath) + sentence(context.debugDescription)
        case let .valueNotFound(type, context):
            return at(context.codingPath) + "expected \(type), but found null"
        case let .dataCorrupted(context):
            return at(context.codingPath) + sentence(context.debugDescription)
        @unknown default:
            return .init(describing: error)
        }
    }

    /// The type and message of a business error thrown by an `@Invocable` method, as sent to JavaScript.
    static func describe(thrown error: any Error) -> (type: String, message: String) {
        let type = String(describing: Swift.type(of: error))
        let message = (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
        return (type, message)
    }
}

// MARK: - StringKey

struct StringKey: CodingKey {
    let stringValue: String
    var intValue: Int? {
        nil
    }

    /// Creates a key with the given name.
    init(_ stringValue: String) {
        self.stringValue = stringValue
    }

    /// Creates a key with the given name.
    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Returns `nil`: these keys are never integers.
    init?(intValue: Int) {
        nil
    }
}
