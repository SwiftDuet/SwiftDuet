@testable import SwiftDuet
import Foundation
import Testing

/// The tests of what Linux does. They run one at a time, because they share the screen and the webview's processes.
@MainActor
@Suite(.serialized)
enum LinuxTests {
}

/// What the tests need to know about the session they run in.
enum Session {
    /// Whether the process has a display to show windows on, Wayland's or X11's.
    static var hasScreen: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["WAYLAND_DISPLAY"] != nil || environment["DISPLAY"] != nil
    }

    /// Prepares the process for the tests' windows, the first time it's called.
    @MainActor
    static func prepare() {
        _ = isPrepared
    }

    /// Keeps the application running when the tests close their windows.
    @MainActor
    private static let isPrepared: Void = {
        Desktop.shared.terminatesAfterLastWindowClosed = false
    }()
}

/// Waits until `condition` is true, or the time is over.
///
/// - Returns: Whether the condition became true.
@MainActor
func wait(atMost limit: Duration = .seconds(20), until condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < end else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
