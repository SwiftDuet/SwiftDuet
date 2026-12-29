@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayer

/// The end of a process whose code is in a DLL, as the tests' is: Windows terminates the other threads before the
/// functions registered with `atexit` run.
struct ProcessExitTests {
    @Test func aRunningProcessIsNotEnding() {
        #expect(!WLIsProcessEnding())
    }

    /// The log's queue is still writing when the process exits, which mustn't wait for it.
    @Test(.timeLimit(.minutes(1)))
    func exitingWhileTheLogIsBeingWrittenEnds() async {
        await #expect(processExitsWith: .success) {
            for index in 0 ..< 10000 {
                LogPrinter.standardOutput.enqueue(
                    LogPrinter.Entry(date: Date(), level: .info, label: "Tests", message: "\(index)")
                )
            }
            exit(EXIT_SUCCESS)
        }
    }
}
