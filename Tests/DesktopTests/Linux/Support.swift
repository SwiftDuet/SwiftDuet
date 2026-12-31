@testable import SwiftDuet
import Foundation
import Testing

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

/// The process identifiers of WebKit's web processes that this process started, directly or through their sandbox.
func webProcesses() -> Set<pid_t> {
    /// The name and the parent of a process that hasn't ended, from `/proc/<process>/stat`.
    func status(of process: pid_t) -> (name: Substring, parent: pid_t)? {
        // The name is between parentheses, and may have some of its own; the state and the parent come after it.
        guard let line = try? String(contentsOfFile: "/proc/\(process)/stat", encoding: .utf8),
              let start = line.firstIndex(of: "("), let end = line.lastIndex(of: ")") else {
            return nil
        }
        let fields = line[end...].split(separator: " ")
        guard fields.count > 2, fields[1] != "Z", let parent = pid_t(fields[2]) else {
            return nil
        }
        return (line[line.index(after: start) ..< end], parent)
    }

    let processes = (try? FileManager.default.contentsOfDirectory(atPath: "/proc"))?.compactMap { pid_t($0) } ?? []
    return Set(processes.filter { process in
        // The kernel keeps only the first 15 characters of a name.
        guard let web = status(of: process), web.name == "WebKitWebProces" else {
            return false
        }
        var ancestor = web.parent
        while ancestor > 1, ancestor != getpid() {
            ancestor = status(of: ancestor)?.parent ?? 0
        }
        return ancestor == getpid()
    })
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
