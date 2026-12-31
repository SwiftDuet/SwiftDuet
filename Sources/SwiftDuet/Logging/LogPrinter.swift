import Foundation

// MARK: - LogPrinter

/// Writes log messages asynchronously in submission order on a dedicated serial queue so callers never block on I/O.
///
/// Messages are buffered up to ``capacity`` entries and flushed in batches. If the buffer fills, non-critical messages
/// are dropped and counted until the next flush, which emits a drop-count warning. Critical messages are never dropped
/// and flush synchronously before returning so they are not lost if the process terminates.
final class LogPrinter: @unchecked Sendable {
    /// Queued log entry awaiting formatting and output.
    struct Entry: Sendable, Equatable {
        /// Timestamp when the entry was logged.
        let date: Date
        /// Severity level.
        let level: SDLogger.Level
        /// Label identifying the emitting logger.
        let label: String
        /// Log message text.
        let message: String
    }

    /// Shared standard-output printer configured to flush buffered messages on process exit.
    static let standardOutput: LogPrinter = {
        let printer = LogPrinter { text in
            print(text, terminator: "")
            // Unless it's a terminal, the standard output may keep what's printed for later.
            fflush(nil)
        }
        atexit {
            LogPrinter.standardOutput.flushAtExit()
        }
        return printer
    }()

    /// Logger label used for internal printer diagnostics.
    static let label = "SDLogger"

    /// Maximum buffered non-critical messages allowed before dropping incoming entries.
    let capacity: Int

    /// Sink closure receiving newline-terminated formatted log output.
    private let write: @Sendable (String) -> Void
    /// Serial queue that drains and writes batches asynchronously.
    private let queue = DispatchQueue(label: "SwiftDuet.SDLogger", qos: .utility)
    /// Protects the mutable queue and drop-tracking state below.
    private let lock = NSLock()
    /// Buffered log entries in submission order.
    private var waiting: [Entry] = []
    /// Count of non-critical entries dropped since the last flush.
    private var dropped = 0
    /// Timestamp of the first entry dropped in the current overflow window.
    private var firstDropDate: Date?
    /// Whether a drain work item is currently scheduled on `queue`.
    private var isWriteScheduled = false

    /// Creates a printer with the given buffer capacity and output writer.
    ///
    /// - Parameters:
    ///   - capacity: Maximum non-critical entries retained between flushes.
    ///   - write: Closure receiving formatted line output on the printer's queue.
    init(capacity: Int = 10000, write: @escaping @Sendable (String) -> Void) {
        self.capacity = max(capacity, 0)
        self.write = write
    }

    /// Enqueues an entry for asynchronous output, or flushes synchronously if critical.
    ///
    /// Non-critical entries are dropped and counted when the buffer is full; critical entries are always queued (along
    /// with any accumulated drop notice) and flushed immediately.
    func enqueue(_ entry: Entry) {
        let isCritical = entry.level == .critical
        let schedules: Bool = lock.withLock {
            guard waiting.count < capacity || isCritical else {
                if dropped == 0 {
                    firstDropDate = entry.date
                }
                dropped += 1
                return false
            }
            if let notice = takeDropNotice() {
                waiting.append(notice)
            }
            waiting.append(entry)
            guard !isWriteScheduled else {
                return false
            }
            isWriteScheduled = true
            return true
        }
        if schedules {
            queue.async {
                self.writeWaiting()
            }
        }
        if isCritical {
            flush()
        }
    }

    /// Blocks until all entries queued so far have been written.
    ///
    /// Must not be called from the printer's own queue, as that would deadlock.
    func flush() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            writeWaiting()
        }
    }

    /// Flushes from an `atexit` handler, unless the thread that writes may already be gone.
    ///
    /// On Windows, the handlers registered by a DLL, as a test target is, run once the system has terminated every
    /// other thread. One terminated while writing still owns the queue, so ``flush()`` would wait forever and the
    /// process would never exit. What wasn't yet written is then lost.
    func flushAtExit() {
        #if os(Windows)
            guard !WindowsThread.isProcessEnding else {
                return
            }
        #endif
        flush()
    }

    /// Drains buffered entries (plus any drop notice) and passes them to `write`. Must run on `queue`.
    private func writeWaiting() {
        let entries: [Entry] = lock.withLock {
            var taken = waiting
            if let notice = takeDropNotice() {
                taken.append(notice)
            }
            waiting = []
            isWriteScheduled = false
            return taken
        }
        guard !entries.isEmpty else {
            return
        }
        let timeZone = TimeZone.current
        write(entries.map { Self.line(for: $0, timeZone: timeZone) }.joined())
    }

    /// Builds a warning entry summarizing dropped entries and resets the drop counters, or returns `nil` if none were
    /// dropped. Must be called with `lock` held.
    private func takeDropNotice() -> Entry? {
        guard dropped > 0 else {
            return nil
        }
        let count = dropped
        let date = firstDropDate ?? Date()
        dropped = 0
        firstDropDate = nil
        let messages = count == 1 ? "1 message was" : "\(count) messages were"
        return Entry(
            date: date,
            level: .warning,
            label: Self.label,
            message: "\(messages) dropped, because they were logged faster than they could be written"
        )
    }

    /// Formats `entry` as a single newline-terminated line containing its millisecond ISO 8601 timestamp, logger label,
    /// severity level, and message.
    ///
    /// Example: `2026-12-02T11:15:30.500+0100 [com.example.Clicker.Counter] warning: The counter overflowed`.
    ///
    /// - Parameters:
    ///   - entry: Log entry to format.
    ///   - timeZone: Time zone used for formatting the timestamp.
    /// - Returns: The formatted log line.
    static func line(for entry: Entry, timeZone: TimeZone) -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: timeZone)
        return "\(entry.date.formatted(style)) [\(entry.label)] \(entry.level): \(entry.message)\n"
    }
}
