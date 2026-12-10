import Foundation

// MARK: - ContentProcessRestarts

/// When a window's page was loaded again after the web engine's process that showed it ended, so that a page that makes
/// its process end, by crashing it or by taking too much memory, isn't loaded again over and over.
///
/// A window loads its page again at most ``limit`` times within ``period``; after that, it stays blank.
struct ContentProcessRestarts {
    /// The most times that the page is loaded again within ``period``.
    static let limit = 3
    /// The time within which the page is loaded again at most ``limit`` times, in seconds.
    static let period: TimeInterval = 60

    /// When the page was loaded again, within the last ``period``.
    private var times: [TimeInterval] = []

    /// Returns whether the page may be loaded again at `now`, and notes that it is if it may: if it was loaded again
    /// fewer than ``limit`` times within the ``period`` before `now`.
    ///
    /// - Parameter now: The time of the restart, in seconds, from a clock that only goes forward, such as the system's
    /// uptime.
    /// - Returns: `true` if the page may be loaded again.
    mutating func allowsRestart(at now: TimeInterval) -> Bool {
        times.removeAll { now - $0 >= Self.period }
        guard times.count < Self.limit else {
            return false
        }
        times.append(now)
        return true
    }
}
