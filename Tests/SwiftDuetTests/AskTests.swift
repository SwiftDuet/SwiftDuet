@testable import SwiftDuet
import Foundation
import Testing

/// A window that declares its questions with `@Ask`.
@Exposed
final class QuestionWindow: Window {
    override var page: any Page {
        LiteralPage(html: "")
    }

    @Ask func isPlaying(video: String) async throws(AskError) -> Bool
    @Ask("pick") func choose(_ options: [String], in place: String) async throws(AskError) -> String?
    @Ask(timeout: .milliseconds(20)) func slow() async throws(AskError) -> Bool
    @Ask(timeout: 0.02) func quick() async throws(AskError) -> Bool
    @Ask(timeout: nil) func patient() async throws(AskError) -> Bool
}

/// Questions from Swift to the page (`ask`), with a bridge whose messages are recorded instead of sent.
@MainActor
struct AskTests {
    /// Starts asking `name` in a new task, as the code that `@Ask` generates does, and returns the task.
    private func ask<Answer: Decodable & Sendable>(
        _ connection: Connection<CounterWindow>,
        _ name: String,
        _ arguments: [String: String] = [:],
        as type: Answer.Type,
        timeout: TimeInterval? = 10
    ) -> Task<Answer, any Error> {
        let window = connection.window
        return Task {
            try await window.__swiftDuetAsk(name, arguments, as: type, timeout: timeout)
        }
    }

    /// Lets the tasks started by the test run until `condition` holds, or fails after many attempts.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 1000 where !condition() {
            await Task.yield()
        }
        #expect(condition())
    }

    /// The error a task ended with, if it's an ``AskError``.
    private func askError(_ task: Task<some Sendable, any Error>) async -> AskError? {
        do {
            _ = try await task.value
            return nil
        }
        catch {
            return error as? AskError
        }
    }

    /// A ready connection: the page has said `hello` and the state was sent.
    private func readyConnection() -> Connection<CounterWindow> {
        readyConnection(CounterWindow())
    }

    /// A ready connection to `window`: the page has said `hello` and the state was sent.
    private func readyConnection<W: Window>(_ window: W) -> Connection<W> {
        let connection = Connection(window)
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        return connection
    }

    @Test func questionsAreSentWhenThePageIsReady() async throws {
        let connection = readyConnection()
        let task = ask(connection, "isPlaying", ["video": "intro"], as: Bool.self)
        await waitUntil { connection.messages.count == 1 }
        #expect(connection.messages == [#"{"t":"ask","id":1,"name":"isPlaying","args":{"video":"intro"}}"#])
        connection.receive(#"{"t":"answer","id":1,"ok":true}"#)
        #expect(try await task.value == true)
    }

    @Test func anAnswerGivenWhileTheQuestionIsSentIsTaken() async throws {
        final class Box {
            var bridge: Bridge?
        }
        let box = Box()
        let window = CounterWindow()
        let bridge = Bridge(window: window) { message in
            if message.hasPrefix(#"{"t":"ask""#) {
                box.bridge?.receive(#"{"t":"answer","id":1,"ok":true}"#)
            }
        }
        box.bridge = bridge
        window.bridge = bridge
        bridge.receive(#"{"t":"hello"}"#)
        let task = Task {
            try await window.__swiftDuetAsk("isPlaying", ["video": "intro"], as: Bool.self, timeout: 2)
        }
        #expect(try await task.value == true)
    }

    @Test func questionsWaitForHelloAndFollowTheState() async throws {
        let connection = Connection(CounterWindow())
        let task = ask(connection, "canClose", as: Bool.self)
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(connection.messages.isEmpty)
        connection.receive(#"{"t":"hello"}"#)
        #expect(connection.messages.count == 2)
        #expect(connection.messages.first?.hasPrefix(#"{"t":"tell""#) == true)
        #expect(connection.messages.last == #"{"t":"ask","id":1,"name":"canClose","args":{}}"#)
        connection.receive(#"{"t":"answer","id":1,"ok":false}"#)
        #expect(try await task.value == false)
    }

    @Test func optionalAnswersAcceptNull() async throws {
        let connection = readyConnection()
        let task = ask(connection, "selection", as: String?.self)
        await waitUntil { connection.messages.count == 1 }
        connection.receive(#"{"t":"answer","id":1,"ok":null}"#)
        #expect(try await task.value == nil)
    }

    @Test func answersOfTheWrongTypeAreAProgrammingError() async {
        let connection = readyConnection()
        let recorder = ProgrammingErrorRecorder()
        let task = ProgrammingErrors.$recorder.withValue(recorder) {
            ask(connection, "canClose", as: Bool.self)
        }
        await waitUntil { connection.messages.count == 1 }
        connection.receive(#"{"t":"answer","id":1,"ok":"yes"}"#)
        guard case .protocolError? = await askError(task) else {
            Issue.record("expected .protocolError")
            return
        }
        #expect(recorder.messages.count == 1)
        #expect(recorder.messages.first?.contains("is not a Bool") == true)
    }

    @Test func eachAnswerIsDecodedAsItsQuestionExpects() async throws {
        let connection = readyConnection()
        let name = ask(connection, "name", as: String.self)
        await waitUntil { connection.messages.count == 1 }
        let sizes = ask(connection, "sizes", as: [Int].self)
        await waitUntil { connection.messages.count == 2 }
        connection.receive(#"{"t":"answer","id":2,"ok":[1,2]}"#)
        connection.receive(#"{"t":"answer","id":1,"ok":"Ada"}"#)
        #expect(try await name.value == "Ada")
        #expect(try await sizes.value == [1, 2])
    }

    @Test func handlerErrorsAreReported() async {
        let connection = readyConnection()
        let missing = ask(connection, "missing", as: Bool.self)
        let broken = ask(connection, "broken", as: Bool.self)
        await waitUntil { connection.messages.count == 2 }
        connection.receive(#"{"t":"answer","id":1,"error":{"type":"NoAnswer","message":"none"}}"#)
        connection.receive(#"{"t":"answer","id":2,"error":{"type":"RangeError","message":"out of range"}}"#)
        guard case .noAnswer? = await askError(missing) else {
            Issue.record("expected .noAnswer")
            return
        }
        guard case let .failed(type, message)? = await askError(broken) else {
            Issue.record("expected .failed")
            return
        }
        #expect(type == "RangeError")
        #expect(message == "out of range")
    }

    @Test func lateAnswersAreIgnored() async {
        let connection = readyConnection()
        let recorder = ProgrammingErrorRecorder()
        let task = ask(connection, "slow", as: Bool.self, timeout: 0.02)
        guard case .timeout? = await askError(task) else {
            Issue.record("expected .timeout")
            return
        }
        connection.clear()
        ProgrammingErrors.$recorder.withValue(recorder) {
            connection.receive(#"{"t":"answer","id":1,"ok":true}"#)
            connection.receive(#"{"t":"answer","id":1,"ok":"of another type"}"#)
        }
        #expect(recorder.messages.isEmpty)
        #expect(connection.messages.isEmpty)
    }

    @Test func navigationCancelsOnlyTheQuestionsAlreadySent() async throws {
        let connection = readyConnection()
        let sent = ask(connection, "first", as: Bool.self)
        await waitUntil { connection.messages.count == 1 }
        connection.bridge.navigationStarted()
        guard case .cancelled? = await askError(sent) else {
            Issue.record("expected .cancelled")
            return
        }

        let waiting = ask(connection, "second", as: Bool.self)
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        connection.bridge.navigationStarted()
        connection.receive(#"{"t":"hello"}"#)
        #expect(connection.messages.last == #"{"t":"ask","id":2,"name":"second","args":{}}"#)
        connection.receive(#"{"t":"answer","id":2,"ok":true}"#)
        #expect(try await waiting.value == true)
    }

    @Test func closingTheBridgeCancelsEveryQuestion() async {
        let connection = Connection(CounterWindow())
        let waiting = ask(connection, "waiting", as: Bool.self)
        connection.receive(#"{"t":"hello"}"#)
        let sent = ask(connection, "sent", as: Bool.self)
        await waitUntil { connection.messages.count == 3 }
        connection.window.bridge = nil
        for task in [waiting, sent] {
            guard case .cancelled? = await askError(task) else {
                Issue.record("expected .cancelled")
                return
            }
        }
    }

    @Test func cancellingTheTaskCancelsTheQuestion() async {
        let connection = readyConnection()
        let task = ask(connection, "slow", as: Bool.self)
        await waitUntil { connection.messages.count == 1 }
        task.cancel()
        guard case .cancelled? = await askError(task) else {
            Issue.record("expected .cancelled")
            return
        }
    }

    @Test func argumentsMustBeAnObject() async {
        let connection = readyConnection()
        let window = connection.window
        let recorder = ProgrammingErrorRecorder()
        let task = ProgrammingErrors.$recorder.withValue(recorder) {
            Task { try await window.__swiftDuetAsk("sum", [1, 2], as: Int.self, timeout: .seconds(10)) }
        }
        guard case .protocolError? = await askError(task) else {
            Issue.record("expected .protocolError")
            return
        }
        #expect(recorder.messages.first?.contains("must be an object") == true)
        #expect(connection.messages.isEmpty)
    }

    @Test func argumentsWithALargeIntegerAreNotSent() async {
        let connection = readyConnection()
        let window = connection.window
        let recorder = ProgrammingErrorRecorder()
        let task = ProgrammingErrors.$recorder.withValue(recorder) {
            Task { try await window.__swiftDuetAsk("refund", ["id": Int64.max], as: Bool.self, timeout: 10) }
        }
        guard case .protocolError? = await askError(task) else {
            Issue.record("expected .protocolError")
            return
        }
        #expect(recorder.messages.count == 1)
        #expect(recorder.messages.first?.hasPrefix("the arguments of the question 'refund'") == true)
        #expect(recorder.messages.first?.contains("9223372036854775807 is too large for JavaScript") == true)
        #expect(connection.messages.isEmpty)
    }

    @Test func answersWithALargeIntegerAreAProgrammingError() async throws {
        let connection = readyConnection()
        let recorder = ProgrammingErrorRecorder()
        let task = ProgrammingErrors.$recorder.withValue(recorder) {
            ask(connection, "sale", as: Int64.self)
        }
        await waitUntil { connection.messages.count == 1 }
        connection.receive(#"{"t":"answer","id":1,"ok":9007199254740992}"#)
        guard case .protocolError? = await askError(task) else {
            Issue.record("expected .protocolError")
            return
        }
        #expect(recorder.messages.count == 1)
        #expect(recorder.messages.first?.contains("9007199254740992 is too large for JavaScript") == true)

        let weight = ask(connection, "weight", as: Double.self)
        await waitUntil { connection.messages.count == 2 }
        connection.receive(#"{"t":"answer","id":2,"ok":9007199254740992}"#)
        #expect(try await weight.value == 9_007_199_254_740_992)
    }

    @Test func askingWithoutABridgeIsAProgrammingError() async {
        let window = CounterWindow()
        let recorder = ProgrammingErrorRecorder()
        let task = ProgrammingErrors.$recorder.withValue(recorder) {
            Task { try await window.__swiftDuetAsk("canClose", [String: String](), as: Bool.self, timeout: nil) }
        }
        guard case .protocolError? = await askError(task) else {
            Issue.record("expected .protocolError")
            return
        }
        #expect(recorder.messages.first?.contains("the window is not attached") == true)
    }

    @Test(arguments: [
        #"{"t":"answer","id":1}"#,
        #"{"t":"answer","id":1,"ok":true,"error":{"type":"E","message":"m"}}"#,
        #"{"t":"answer","id":1,"error":{"type":"E"}}"#,
        #"{"t":"answer","id":1,"ok":true,"extra":0}"#,
    ])
    func invalidAnswersEndTheQuestionWithoutAReply(answer: String) async {
        let connection = readyConnection()
        let task = ask(connection, "canClose", as: Bool.self)
        await waitUntil { connection.messages.count == 1 }
        connection.clear()
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder) {
            connection.receive(answer)
        }
        guard case .protocolError? = await askError(task) else {
            Issue.record("expected .protocolError")
            return
        }
        #expect(recorder.messages.count == 1)
        #expect(connection.messages.isEmpty)
    }

    @Test func askMethodsSendTheirNameAndArguments() async throws {
        let connection = Connection(QuestionWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        let window = connection.window

        let playing = Task { try await window.isPlaying(video: "intro") }
        await waitUntil { connection.messages.count == 1 }
        #expect(connection.messages.last == #"{"t":"ask","id":1,"name":"isPlaying","args":{"video":"intro"}}"#)
        connection.receive(#"{"t":"answer","id":1,"ok":true}"#)
        #expect(try await playing.value == true)

        let choice = Task { try await window.choose(["a", "b"], in: "menu") }
        await waitUntil { connection.messages.count == 2 }
        let message = try #require(connection.messages.last)
        let object = try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
        #expect(object?["name"] as? String == "pick")
        let arguments = object?["args"] as? [String: Any]
        #expect(arguments?["options"] as? [String] == ["a", "b"])
        #expect(arguments?["in"] as? String == "menu")
        connection.receive(#"{"t":"answer","id":2,"ok":null}"#)
        #expect(try await choice.value == nil)
    }

    @Test func askMethodsUseTheirTimeout() async throws {
        let connection = readyConnection(QuestionWindow())
        let window = connection.window
        let slow = Task { try await window.slow() }
        guard case .timeout? = await askError(slow) else {
            Issue.record("expected .timeout")
            return
        }
        let quick = Task { try await window.quick() }
        guard case .timeout? = await askError(quick) else {
            Issue.record("expected .timeout")
            return
        }

        let patient = Task { try await window.patient() }
        try? await Task.sleep(for: .milliseconds(50))
        connection.receive(#"{"t":"answer","id":3,"ok":true}"#)
        #expect(try await patient.value == true)
    }
}
