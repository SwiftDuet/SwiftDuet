import Foundation

// MARK: - ContentProcessRestarts

/// Rate-limits automatic page reloads after web content process termination (e.g. from crashes or memory limits) so a
/// crashing page does not reload in an endless loop.
///
/// Allows at most ``limit`` restarts within ``period`` before leaving the window blank.
struct ContentProcessRestarts {
    /// Maximum number of reloads allowed within ``period``.
    static let limit = 3
    /// Sliding window duration, in seconds, over which restarts are counted.
    static let period: TimeInterval = 60

    /// Monotonic timestamps of recent reloads within ``period``.
    private var times: [TimeInterval] = []

    /// Records a reload at `now` and returns `true` if fewer than ``limit`` reloads occurred in the preceding
    /// ``period`` seconds.
    ///
    /// - Parameter now: Current monotonic timestamp in seconds (such as system uptime).
    /// - Returns: `true` if reloading is permitted.
    mutating func allowsRestart(at now: TimeInterval) -> Bool {
        times.removeAll { now - $0 >= Self.period }
        guard times.count < Self.limit else {
            return false
        }
        times.append(now)
        return true
    }
}
