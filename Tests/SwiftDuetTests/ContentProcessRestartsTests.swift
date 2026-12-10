@testable import SwiftDuet
import Foundation
import Testing

struct ContentProcessRestartsTests {
    @Test func thePageLoadsAgainAFewTimesAMinute() {
        var restarts = ContentProcessRestarts()
        let start = ProcessInfo.processInfo.systemUptime
        // The first restart is a minute old at 60 s: one more is allowed then, and then none until the second is.
        let seconds = [0, 1, 2, 3, 59, 60, 60.5, 61]
        let allowed = seconds.map { restarts.allowsRestart(at: start + $0) }
        #expect(allowed == [true, true, true, false, false, true, false, true])
    }
}
