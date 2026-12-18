import Foundation

// MARK: - SDLoggerSink

/// A destination where an ``SDLogger`` writes its log messages.
///
/// A logger writes each message to all of its configured sinks:
///
/// ```swift
/// // During development: log to both the console and a file for bug reports.
/// let logsFolder = URL.cachesDirectory.appending(path: "Logs")
/// let logger = SDLogger(
///     subsystem: "com.example.Clicker",
///     category: "Counter",
///     sinks: [.console, .file(logsFolder.appending(path: "Clicker.log"))]
/// )
///
/// // In tests: capture entries in an in-memory array for assertions.
/// let log = SDLoggerLogArray()
/// let testLogger = SDLogger(subsystem: "com.example.Clicker", category: "Counter", sinks: [.array(log)])
/// testLogger.warning("The counter overflowed")
/// #expect(log.entries.map(\.message) == ["The counter overflowed"])
/// ```
///
/// Console and file sinks write asynchronously on dedicated serial queues in submission order so the calling thread
/// never blocks on I/O. In contrast, ``array(_:)`` appends synchronously on the calling thread so tests can inspect
/// logged entries immediately after a log call returns.
public enum SDLoggerSink: Sendable {
    /// The platform's default console log, selected at build time.
    ///
    /// The underlying backend is chosen in this priority order (also reported by ``SDLogger/destination``):
    /// - **Apple platforms**: Apple's unified system log via `os.Logger` (visible in Console, Xcode, and `log stream`).
    /// - **Other platforms with `WithAppleSwiftLog`**: `swift-log` routed to the application's configured handler.
    /// - **Fallback**: Standard output on a dedicated serial queue.
    ///
    /// This is the default sink when no sinks are specified.
    case console

    /// A log file to which formatted lines are appended in standard output format.
    ///
    /// If the file or its parent directories do not exist, they are created on the first write; any existing contents
    /// are preserved. Loggers targeting the same file share a single serial queue so lines never interleave.
    ///
    /// If opening or writing the file fails, a single warning is emitted to standard output, affected messages are
    /// discarded, and subsequent log calls retry opening the file. Buffered messages are flushed on process exit, and
    /// ``SDLogger/Level/critical`` messages flush synchronously before returning.
    ///
    /// - Parameter url: URL of the log file, such as `URL.cachesDirectory.appending(path: "Logs/Clicker.log")`.
    case file(URL)

    /// An in-memory log array, primarily intended for automated tests.
    ///
    /// Unlike ``console`` and ``file(_:)``, this sink writes **synchronously** on the calling thread so entries are
    /// immediately available in `log` when the logging method returns.
    ///
    /// - Parameter log: Shared ``SDLoggerLogArray`` that receives each logged entry. Multiple loggers can share one
    ///   instance.
    case array(SDLoggerLogArray)
}

// MARK: - SDLoggerLogArray

/// Thread-safe, in-memory storage for log entries written to an ``SDLoggerSink/array(_:)`` sink.
///
/// Pass a shared `SDLoggerLogArray` instance to one or more loggers to capture and inspect their output in tests:
///
/// ```swift
/// let log = SDLoggerLogArray()
/// let logger = SDLogger(subsystem: "com.example.Clicker", category: "Counter", sinks: [.array(log)])
///
/// logger.info("The counter starts at 0")
/// logger.error("The counter overflowed")
///
/// #expect(log.entries.map(\.level) == [.info, .error])
/// log.removeAll()
/// ```
public final class SDLoggerLogArray: @unchecked Sendable {
    /// Protects `storage`.
    private let lock = NSLock()

    /// Stored entries in submission order.
    private var storage: [SDLoggerLogEntry] = []

    /// Snapshot of all entries logged so far, in submission order.
    ///
    /// Returns a copy, so subsequent log calls do not mutate the returned array.
    public var entries: [SDLoggerLogEntry] {
        lock.withLock { storage }
    }

    /// Creates an empty log array.
    public init() {
    }

    /// Removes all stored entries.
    public func removeAll() {
        lock.withLock {
            storage.removeAll()
        }
    }

    /// Appends an entry to the end of the array.
    func append(_ entry: SDLoggerLogEntry) {
        lock.withLock {
            storage.append(entry)
        }
    }
}

// MARK: - SDLoggerLogEntry

/// A captured log entry stored in an ``SDLoggerLogArray``.
public struct SDLoggerLogEntry: Sendable, Hashable {
    /// Timestamp when the message was logged.
    public let date: Date

    /// Severity level of the message.
    public let level: SDLogger.Level

    /// ``SDLogger/subsystem`` of the emitting logger.
    public let subsystem: String

    /// ``SDLogger/category`` of the emitting logger.
    public let category: String

    /// Rendered message text.
    public let message: String

    /// Combined `"<subsystem>.<category>"` label used in console and file output, or just ``subsystem`` when ``category``
    /// is empty.
    public var label: String {
        category.isEmpty ? subsystem : "\(subsystem).\(category)"
    }

    /// Creates a log entry.
    ///
    /// - Parameters:
    ///   - date: Timestamp when the message was logged.
    ///   - level: Severity level of the message.
    ///   - subsystem: Subsystem of the emitting logger.
    ///   - category: Category of the emitting logger.
    ///   - message: Rendered message text.
    public init(date: Date, level: SDLogger.Level, subsystem: String, category: String, message: String) {
        self.date = date
        self.level = level
        self.subsystem = subsystem
        self.category = category
        self.message = message
    }
}
