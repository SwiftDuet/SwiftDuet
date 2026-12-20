import Foundation

// MARK: - ProgrammingErrors

/// Captures programming errors instead of trapping so tests can verify release-build fallback behaviour.
package final class ProgrammingErrorRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    /// Creates an empty recorder.
    package init() {
    }

    package var messages: [String] {
        lock.withLock { recorded }
    }

    /// Adds a programming error's message.
    package func record(_ message: String) {
        lock.withLock { recorded.append(message) }
    }
}

package enum ProgrammingErrors {
    /// When set, programming errors are captured into this recorder and handled using release-build fallback behaviour.
    @TaskLocal package static var recorder: ProgrammingErrorRecorder?

    #if DEBUG
        /// Guards ``storedReporter``, which any thread may read.
        private static let reporterLock = NSLock()
        /// The value of ``reporter``.
        private nonisolated(unsafe) static var storedReporter: (@Sendable (String) -> Void)?

        /// When set, receives programming errors not captured by ``recorder``, allowing execution to continue via the
        /// release-build fallback instead of trapping.
        ///
        /// `SwiftDuetTesting` installs a reporter so programming errors fail the active test with `Issue.record` rather
        /// than aborting the entire test process. Compiled only in debug builds.
        package static var reporter: (@Sendable (String) -> Void)? {
            get {
                reporterLock.withLock { storedReporter }
            }
            set {
                reporterLock.withLock { storedReporter = newValue }
            }
        }
    #endif
}

/// Reports a programming error: traps with `fatalError` in debug builds and logs an error in release builds.
///
/// In release builds, execution continues along the caller's documented fallback path (such as returning a
/// `ProtocolError` reply). The same fallback applies in debug builds when ``ProgrammingErrors/reporter`` is set,
/// forwarding the message to the reporter instead of trapping.
package func programmingError(_ message: String) {
    if let recorder = ProgrammingErrors.recorder {
        recorder.record(message)
        return
    }
    #if DEBUG
        if let reporter = ProgrammingErrors.reporter {
            reporter(message)
            return
        }
        fatalError("SwiftDuet: programming error: \(message)")
    #else
        SDLogger.swiftDuet.error("Programming error: \(message)")
    #endif
}
