import Foundation

// MARK: - ProgrammingErrors

/// Collects programming errors instead of stopping the application, so that tests can check what happens in release
/// builds.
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
    /// When set, programming errors are recorded here and handled as in release builds.
    @TaskLocal package static var recorder: ProgrammingErrorRecorder?
}

/// Reports a programming error: in debug builds, a fatal error; in release builds, an error in the log.
///
/// In release builds, the caller then carries on in the documented way (for example, by replying with a
/// `ProtocolError`).
package func programmingError(_ message: String) {
    if let recorder = ProgrammingErrors.recorder {
        recorder.record(message)
        return
    }
    #if DEBUG
        fatalError("SwiftDuet: programming error: \(message)")
    #else
        SDLogger.swiftDuet.error("Programming error: \(message)")
    #endif
}
