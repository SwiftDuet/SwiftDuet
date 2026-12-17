@testable import SwiftDuet
import Foundation
import Testing
import WinSDK

/// How the instances of an application find each other on Windows, by a mutex of the session's and a window that only
/// receives messages. The tests play both instances in one process, which can claim only once.
@Suite(.serialized)
struct ApplicationInstancesTests {
    @Test func timeoutsAreWholeMillisecondsRoundedUp() {
        #expect(ApplicationInstances.milliseconds(of: .seconds(10)) == 10000)
        #expect(ApplicationInstances.milliseconds(of: .milliseconds(500)) == 500)
        #expect(ApplicationInstances.milliseconds(of: .microseconds(1500)) == 2)
        #expect(ApplicationInstances.milliseconds(of: .nanoseconds(1)) == 1)
        #expect(ApplicationInstances.milliseconds(of: .zero) == 0)
        #expect(ApplicationInstances.milliseconds(of: .milliseconds(-5)) == 0)
        #expect(ApplicationInstances.milliseconds(of: .seconds(Int64.max)) == .max)
    }

    @Test func theFirstInstanceReceivesTheMessagesOfLaterOnes() async throws {
        // Another instance holds the mutex of this name, so this process isn't the first.
        let taken = "SwiftDuetTests.\(UUID())"
        let mutex = try #require(
            "Local\\\(taken).SwiftDuet".withCString(encodedAs: UTF16.self) { name in
                CreateMutexW(nil, false, name)
            }
        )
        defer {
            CloseHandle(mutex)
        }
        #expect(try ApplicationInstances.claim(name: taken) { _ in } == false)

        let name = "SwiftDuetTests.\(UUID())"
        let (messages, received) = AsyncStream.makeStream(of: String.self)
        #expect(try ApplicationInstances.claim(name: name) { message in received.yield(message) })
        // Without the messages, the test ends instead of waiting for ever.
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            received.finish()
        }
        defer {
            deadline.cancel()
        }
        let sent = [#"["myapp://callback?code=1"]"#, "Olá, 🎹", ""]
        for message in sent {
            try ApplicationInstances.send(message, toFirstInstanceNamed: name)
        }
        var arrived: [String] = []
        for await message in messages {
            arrived.append(message)
            if arrived.count == sent.count {
                break
            }
        }
        #expect(arrived == sent)

        // A process claims once at most.
        #expect(throws: WindowsError(result: alreadyInitialized)) {
            try ApplicationInstances.claim(name: "SwiftDuetTests.\(UUID())") { _ in }
        }
    }

    @Test func aMessageForAnApplicationWithoutAFirstInstanceTimesOut() {
        #expect(throws: WindowsError(result: timedOut)) {
            try ApplicationInstances.send("[]", toFirstInstanceNamed: "SwiftDuetTests.\(UUID())", timeout: .zero)
        }
    }
}

/// `HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED)`, whose macro Swift doesn't import.
private let alreadyInitialized = Int32(bitPattern: 0x8007_04DF)

/// `HRESULT_FROM_WIN32(ERROR_TIMEOUT)`, whose macro Swift doesn't import.
private let timedOut = Int32(bitPattern: 0x8007_05B4)
