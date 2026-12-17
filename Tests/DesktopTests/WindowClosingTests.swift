@testable import SwiftDuet
import Foundation
import Testing

/// A window whose `shouldClose()` waits for the test's answers, in the order it was asked.
@MainActor
private final class AskingWindow: Window {
    /// The questions waiting for an answer.
    private var pending: [CheckedContinuation<Bool, Never>] = []
    /// How many times the window was asked.
    private(set) var questions = 0

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>asking</p>")
    }

    override func shouldClose() async -> Bool {
        questions += 1
        return await withCheckedContinuation { pending.append($0) }
    }

    /// Answers the oldest question waiting.
    func answer(_ value: Bool) {
        pending.removeFirst().resume(returning: value)
    }
}

/// A window whose `didClose()` attaches it again and closes it, once.
@MainActor
private final class ReopeningWindow: Window {
    /// How many times the window was closed.
    private(set) var closes = 0

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>reopening</p>")
    }

    override func didClose() {
        closes += 1
        if closes == 1 {
            Desktop.shared.attach(self)
            close()
        }
    }
}

/// Waits until a condition holds, or 10 seconds pass.
@MainActor
private func wait(until condition: () -> Bool) async throws {
    let deadline = Date.now.addingTimeInterval(10)
    while !condition(), Date.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
}

extension ScreenTests {
    /// How the user's requests to close a window, and the application's to terminate, ask it.
    @MainActor
    @Suite(.serialized)
    struct WindowClosingTests {
        @Test func anAnswerToAnEarlierAttachmentDoesntCloseTheWindow() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let window = AskingWindow()
            Desktop.shared.attach(window)
            window.requestClose()
            try await wait { window.questions == 1 }
            window.close()

            Desktop.shared.attach(window)
            defer {
                window.close()
            }
            // The new attachment can be asked while the question of the one before waits.
            window.requestClose()
            try await wait { window.questions == 2 }
            #expect(window.questions == 2)
            window.answer(true)
            try await Task.sleep(for: .milliseconds(50))
            #expect(window.isAttached)
            window.answer(false)
            try await Task.sleep(for: .milliseconds(50))
            #expect(window.isAttached)
            // The new attachment's question ended, so it can be asked again.
            window.requestClose()
            try await wait { window.questions == 3 }
            window.answer(true)
            try await wait { !window.isAttached }
            #expect(!window.isAttached)
        }

        @Test func aWindowThatsAttachedAgainWhenItClosesCanCloseAgain() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let window = ReopeningWindow()
            Desktop.shared.attach(window)
            window.close()
            #expect(window.closes == 2)
            #expect(!window.isAttached)
            #expect(!Desktop.shared.windows.contains { $0 === window })
        }

        @Test func terminationDoesntAskAWindowThatsBeingAskedToClose() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let window = AskingWindow()
            Desktop.shared.attach(window)
            defer {
                window.close()
            }
            window.requestClose()
            try await wait { window.questions == 1 }
            var replies: [Bool] = []
            #expect(Desktop.shared.askToTerminate { replies.append($0) })
            try await wait { !replies.isEmpty }
            #expect(replies == [false])
            #expect(window.questions == 1)
            window.answer(false)
            try await Task.sleep(for: .milliseconds(50))
            #expect(window.isAttached)
        }

        @Test func aRequestToCloseDoesntAskAWindowThatsBeingAskedForTermination() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let window = AskingWindow()
            Desktop.shared.attach(window)
            defer {
                window.close()
            }
            var replies: [Bool] = []
            #expect(Desktop.shared.askToTerminate { replies.append($0) })
            try await wait { window.questions == 1 }
            window.requestClose()
            try await Task.sleep(for: .milliseconds(50))
            #expect(window.questions == 1)
            window.answer(false)
            try await wait { !replies.isEmpty }
            #expect(replies == [false])
            #expect(window.isAttached)
            // The question ended, so the window can be asked again.
            window.requestClose()
            try await wait { window.questions == 2 }
            window.answer(false)
        }
    }
}
