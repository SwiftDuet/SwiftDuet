import Foundation

// MARK: - Bridge

/// Backend endpoint of the window message protocol (section 5.7 of the design).
///
/// Decoupled from any concrete webview: receives JSON strings and emits JSON strings sequentially via `send`.
@MainActor
final class Bridge {
    /// Decoded answer payload from the page.
    ///
    /// Passed from `receive(_:)` to the asking task—both isolated to the main actor, so the payload never leaves it.
    private struct Answer: @unchecked Sendable {
        /// Decoded answer value, or the error produced while decoding it as the expected type.
        let value: Result<Any, any Error>
        /// Raw `answer` JSON message, retained for error reporting.
        let message: String
    }

    /// Pending `ask` question awaiting dispatch or reply.
    private struct Question {
        /// Serialised `ask` JSON message.
        let message: String
        /// Whether the question has been dispatched to the current page; unsent questions are flushed on the next
        /// `hello`.
        var isSent = false
        /// Resumes the calling task with the decoded answer or an error.
        let continuation: CheckedContinuation<Result<Answer, AskError>, Never>
        /// Completes the question with `.timeout` when the deadline elapses.
        var timeout: Task<Void, Never>?
    }

    /// Target window whose page this bridge communicates with.
    private weak var window: Window?
    /// Window exposure metadata (`@Tell` properties and `@Invocable` methods).
    private let exposure: Exposure
    /// Sends a serialised message to the page in FIFO order.
    private let send: (String) -> Void
    /// JSON encoder for outgoing messages.
    private let encoder = JSON.makeEncoder()
    /// JSON decoder for incoming messages, configured with `contents` in `userInfo`.
    private let decoder = JSON.makeDecoder()
    /// Lookup table for decoding invocation arguments and question answers in a single pass.
    private let contents: MessageContents
    /// Window class name used in diagnostic messages.
    private let windowName: String
    /// Pending questions keyed by request ID.
    private var questions: [Int: Question] = [:]
    /// Next question ID; questions use a separate sequence from invocations.
    private var nextQuestionID = 1
    /// Whether the page has sent `hello`. Initial `tell` updates are suppressed until `hello`, which flushes all state.
    private(set) var isReady = false
    /// Whether the page was ready before the current navigation began, allowing failed navigations to restore state.
    private var wasReadyBeforeNavigation = false
    /// Files dropped on the page, keyed by the ID of the `fileDrop` message that asks the page for their drop zone.
    private var pendingDrops: [Int: [URL]] = [:]
    /// Next ID of a `fileDrop` message.
    private var nextDropID = 1

    /// Creates a bridge for `window` that delivers outgoing messages sequentially through `send`.
    init(window: Window, send: @escaping (String) -> Void) {
        self.window = window
        exposure = .of(type(of: window))
        contents = MessageContents(invocables: exposure.invocables)
        decoder.userInfo[MessageContents.key] = contents
        self.send = send
        windowName = String(describing: type(of: window))
    }

    // MARK: Page lifecycle

    /// Handles the start of a main-frame navigation, where the incoming page will announce itself with `hello`.
    ///
    /// Cancels in-flight questions already sent to the previous page while keeping unsent questions queued for the new
    /// page.
    func navigationStarted() {
        wasReadyBeforeNavigation = wasReadyBeforeNavigation || isReady
        isReady = false
        pendingDrops = [:]
        for (id, question) in questions where question.isSent {
            finish(id, with: .failure(.cancelled))
        }
    }

    /// Tears down the bridge when the window closes or changes pages, cancelling all pending questions.
    func close() {
        isReady = false
        pendingDrops = [:]
        for id in questions.keys {
            finish(id, with: .failure(.cancelled))
        }
    }

    /// Restores readiness when a navigation fails before committing, re-sending full state and queued questions to the
    /// surviving page.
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

    /// Sends the updated value of a `@Tell` property.
    func tell(name: String, property: String, value: some Encodable) {
        guard isReady, let member = member(name, property: property, of: windowName, value: value) else {
            return
        }
        sendTell(member)
    }

    /// Sends a `tell` snapshot containing every `@Tell` property.
    private func sendAllState() {
        guard let window else {
            return
        }
        let members = exposure.tells.compactMap { tell in
            member(tell.name, property: tell.property, of: tell.owner, value: tell.value(window))
        }
        sendTell(members.joined(separator: ","))
    }

    /// Returns the member of a `tell` message for the property `property` of `owner`, or `nil`, after a programming
    /// error, if `value` can't be represented in JSON.
    private func member(_ name: String, property: String, of owner: String, value: some Encodable) -> String? {
        JSON.encode(value, with: encoder, subject: "property '\(property)' of \(owner)").map { json in
            JSON.string(name, with: encoder) + ":" + json
        }
    }

    /// Sends a `tell` message with `members`, separated by commas.
    private func sendTell(_ members: String) {
        send(#"{"t":"tell","values":{"# + members + "}}")
    }

    /// Tells the page that a drag carrying files moved to `point`, in CSS pixels, so it highlights the drop zone there,
    /// or that the drag left the page, when `point` is `nil`.
    ///
    /// - Returns: Whether the page has said `hello`, so that the message was sent.
    func fileDragMoved(to point: Point?) -> Bool {
        guard isReady else {
            return false
        }
        if let point {
            send(#"{"t":"fileDrag","x":"# + Self.coordinate(point.x) + #","y":"# + Self.coordinate(point.y) + "}")
        }
        else {
            send(#"{"t":"fileDrag"}"#)
        }
        return true
    }

    /// Keeps `urls`, dropped on the page at `point`, in CSS pixels, and asks the page which drop zone is there; its
    /// `drop` reply gives them to the window.
    ///
    /// - Returns: Whether the page has said `hello`, so that the message was sent.
    func filesDropped(_ urls: [URL], at point: Point) -> Bool {
        guard isReady, !urls.isEmpty else {
            return false
        }
        let id = nextDropID
        nextDropID += 1
        pendingDrops[id] = urls
        send(
            #"{"t":"fileDrop","id":\#(id),"x":"# + Self.coordinate(point.x) + #","y":"# + Self.coordinate(point.y)
                + "}"
        )
        return true
    }

    /// Formats a coordinate as a JSON number, `0` if it isn't finite.
    private static func coordinate(_ value: Double) -> String {
        value.isFinite ? String(value) : "0"
    }

    /// Sends a question to the page and awaits its answer (section 5.10 of the design).
    ///
    /// If the page has not yet sent `hello`, the question waits until readiness or `timeout` (in seconds).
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

    /// Registers a new question, starts its timeout timer (in seconds), and dispatches it immediately if the page is
    /// ready.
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

    /// Dispatches queued questions in the order they were asked once the page becomes ready.
    private func sendWaitingQuestions() {
        for id in questions.keys.sorted() where questions[id]?.isSent == false {
            questions[id]?.isSent = true
            if let message = questions[id]?.message {
                send(message)
            }
        }
    }

    /// Completes pending question `id` (if still active) and resumes its waiting task.
    private func finish(_ id: Int, with result: Result<Answer, AskError>) {
        guard let question = questions.removeValue(forKey: id) else {
            return
        }
        contents.answers[id] = nil
        question.timeout?.cancel()
        question.continuation.resume(returning: result)
    }

    /// Sends a successful JSON result for invocation `id`.
    private func reply(_ id: Int, result json: String) {
        send(#"{"id":\#(id),"ok":\#(json)}"#)
    }

    /// Sends a `BeError` rejection for invocation `id` with the given type and message.
    private func reply(_ id: Int, errorType type: String, message: String) {
        let error = #"{"type":"# + JSON.string(type, with: encoder) + #","message":"#
            + JSON.string(message, with: encoder) + "}"
        send(#"{"id":\#(id),"error":\#(error)}"#)
    }

    // MARK: JavaScript → Swift

    /// Processes an incoming JSON message from the page, decoding its envelope and typed payload in one pass.
    ///
    /// - Parameters:
    ///   - text: The message's JSON text.
    ///   - files: The paths of the files that came with the message, as WebView2's `postMessageWithAdditionalObjects`
    ///     gives them on Windows, or `nil` where nothing can come with a message.
    func receive(_ text: String, files: [URL]? = nil) {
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
        case let .drop(id, zone):
            drop(id: id, zone: zone, files: files, text: text)
        }
    }

    /// Gives the window the files of a `drop` message: those kept for its `id`, on macOS and Linux, or those that came
    /// with it, on Windows; when `zone` is `nil`, they were dropped outside the page's drop zones, and are ignored.
    private func drop(id: Int?, zone: String?, files: [URL]?, text: String) {
        guard let window else {
            return
        }
        guard window.configuration.platformAcceptsFileDrops else {
            fail(
                nil,
                "the page dropped files, but the window doesn't accept them: give its configuration "
                    + "acceptsFileDrops(true). JSON received: \(text)"
            )
            return
        }
        let urls: [URL]
        if let id {
            guard let kept = pendingDrops.removeValue(forKey: id) else {
                fail(nil, "the page answered a drop that wasn't asked for, \(id). JSON received: \(text)")
                return
            }
            urls = kept
        }
        else {
            guard let files, !files.isEmpty else {
                SDLogger.swiftDuet.warning(
                    "\(windowName): files dropped on the page arrived without their paths, which on Windows only a "
                        + "WebView2 Runtime with postMessageWithAdditionalObjects gives"
                )
                return
            }
            urls = files
        }
        if let zone {
            window.didDropFiles(urls, on: zone)
        }
    }

    /// Reports a non-string message payload (such as a raw object passed directly to `postMessage`).
    func receiveInvalidBody(_ body: String) {
        fail(nil, "messages must be JSON text, made with JSON.stringify; received: \(body)")
    }

    /// Validates an invocation, calls the matching `@Invocable` method, and sends the result or error reply.
    ///
    /// `arguments` holds the decoded argument tuple or decoding error, or `nil` if `name` is unknown.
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

    /// Reports a protocol programming error. In release builds, sends a `ProtocolError` rejection when `id` is present
    /// so its `Promise` does not hang; messages without an `id` are dropped.
    private func fail(_ id: Int?, _ message: String) {
        programmingError("\(windowName): \(message)")
        if let id {
            reply(id, errorType: "ProtocolError", message: message)
        }
    }
}

#if DEBUG

    // MARK: - Bridge + Testing

    /// The outcome of ``Bridge/expire(_:)`` for a given `@Ask` question.
    package enum QuestionExpiry: Equatable, Sendable {
        /// The question was ended immediately with ``AskError/timeout``.
        case expired
        /// The question has no timeout and therefore cannot expire.
        case noTimeLimit
        /// No pending question exists with the given identifier.
        case notPending
    }

    extension Bridge {
        /// Immediately expires the pending `@Ask` question `id` with ``AskError/timeout`` (for `SwiftDuetTesting`).
        ///
        /// Compiled only in debug builds.
        ///
        /// - Parameter id: The question's identifier from its `ask` message.
        /// - Returns: Whether the question expired, or why it could not.
        func expire(_ id: Int) -> QuestionExpiry {
            guard let question = questions[id] else {
                return .notPending
            }
            guard question.timeout != nil else {
                return .noTimeLimit
            }
            finish(id, with: .failure(.timeout))
            return .expired
        }

        /// Returns whether the `@Ask` question `id` is still awaiting an answer (for `SwiftDuetTesting`).
        ///
        /// - Parameter id: The question's identifier from its `ask` message.
        func isPending(_ id: Int) -> Bool {
            questions[id] != nil
        }
    }
#endif

// MARK: - MessageContents

/// Context-dependent decoders for invocation arguments (by method name) and question answers (by question ID).
///
/// Stored in the decoder's `userInfo` so `IncomingMessage` can decode payloads in a single pass rather than scanning
/// multi-megabyte payloads twice.
///
/// Never shared across threads: both the decoder and bridge live exclusively on the main actor.
private final class MessageContents: @unchecked Sendable {
    /// Decoder `userInfo` key for `MessageContents`.
    static let key = CodingUserInfoKey(rawValue: "SwiftDuet.MessageContents")!

    /// Exposed `@Invocable` methods keyed by JavaScript name.
    let invocables: [String: __SwiftDuetRegistry.Invocable]
    /// Answer decoders for pending questions, keyed by question ID.
    var answers: [Int: (KeyedDecodingContainer<StringKey>) throws -> Any] = [:]

    /// Creates a message-decoding context for a window's exposed methods with no pending answers.
    init(invocables: [String: __SwiftDuetRegistry.Invocable]) {
        self.invocables = invocables
    }
}

// MARK: - IncomingMessage

/// Message envelope sent from JavaScript: `{"t":"hello"}`, `{"t":"invoke","id":7,"name":"click","args":{…}}`,
/// `{"t":"answer","id":3,"ok":…}`, `{"t":"drag","clicks":1}`, or `{"t":"drop","id":4,"zone":"attachments"}`.
///
/// Requires `MessageContents` in the decoder's `userInfo`.
private enum IncomingMessage: Decodable {
    case hello
    /// Decoded invocation arguments or decoding error, or `nil` if `name` is unknown.
    case invoke(id: Int, name: String, argumentKeys: [String], arguments: Result<Any, any Error>?)
    /// Decoded question answer or decoding error, or `nil` if no pending question matches `id`.
    case answer(id: Int, value: Result<Any, any Error>?)
    /// Rejected or failed question handler, carrying the JavaScript error name and message.
    case failedAnswer(id: Int, type: String, message: String)
    /// Pointer down on a page drag region with `clicks` consecutive clicks.
    case drag(clicks: Int)
    /// Files dropped on the drop zone named `zone`, or outside the drop zones when `nil`: the reply to the `fileDrop`
    /// message `id`, or, without `id`, a drop whose files came with the message.
    case drop(id: Int?, zone: String?)

    /// Decodes a message while rejecting unknown types and unexpected keys.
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
        case "drop":
            try Self.checkKeys(of: container, allowed: ["t", "id", "zone"])
            self = try .drop(
                id: container.decodeIfPresent(Int.self, forKey: StringKey("id")),
                zone: container.decode(String?.self, forKey: StringKey("zone"))
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: StringKey("t"),
                in: container,
                debugDescription: "Unknown message type '\(type)'."
            )
        }
    }

    /// Throws `DecodingError.dataCorrupted` if `container` contains any key outside `allowed`.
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

/// Best-effort extractor for `t` and `id` fields from an otherwise invalid message so errors can be routed back.
private struct MessageProbe: Decodable {
    /// Message type, if present as a string.
    let type: String?
    /// Message identifier, if present as an integer.
    let id: Int?

    /// Decodes each field independently so one malformed field does not mask the other.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: StringKey.self)
        type = try? container.decode(String.self, forKey: StringKey("t"))
        id = try? container.decode(Int.self, forKey: StringKey("id"))
    }
}

// MARK: - ErrorText

enum ErrorText {
    /// Formats a coding error cleanly for diagnostics.
    ///
    /// - Parameter inArguments: Whether the error occurred inside an invocation's `args` object, adjusting paths to
    /// name arguments rather than JSON keys.
    static func describe(_ error: any Error, inArguments: Bool = false) -> String {
        if case let EncodingError.invalidValue(_, context) = error {
            let path = CodingPath.describe(context.codingPath)
            return (path.isEmpty ? "" : "at '\(path)', ") + context.debugDescription
        }
        guard let error = error as? DecodingError else {
            return .init(describing: error)
        }
        /// Formats the error location prefix, such as `"argument 'point.x': "`.
        func at(_ path: [any CodingKey]) -> String {
            let text = CodingPath.describe(inArguments ? Array(path.dropFirst()) : path)
            if text.isEmpty {
                return ""
            }
            return inArguments ? "argument '\(text)': " : "'\(text)': "
        }
        /// Strips a trailing full stop from `text` so it can be embedded mid-sentence.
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

    /// Formats a domain error thrown by an `@Invocable` method for transmission to JavaScript.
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

    /// Creates a key with the given string name.
    init(_ stringValue: String) {
        self.stringValue = stringValue
    }

    /// Creates a key with the given string name.
    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Always returns `nil` because these keys are strictly string-based.
    init?(intValue: Int) {
        nil
    }
}
