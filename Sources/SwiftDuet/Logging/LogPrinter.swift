import Foundation

// MARK: - LogPrinter

/// Writes log messages as lines of text, by a queue of its own, in the order in which they were logged, so that logging
/// never waits for the output.
///
/// The messages wait in a buffer until the queue writes them, all those waiting at once. The buffer holds ``capacity``
/// messages: when it's full, further ones are dropped and counted until the queue empties it, and the count is written
/// after the messages that were waiting. A critical message is never dropped, and waits until it's written, so it isn't
/// lost if the process ends next.
final class LogPrinter: @unchecked Sendable {
    /// A message waiting to be written.
    struct Entry: Sendable, Equatable {
        /// When the message was logged.
        let date: Date
        /// How severe it is.
        let level: SDLogger.Level
        /// The label of the logger that logged it.
        let label: String
        /// The message.
        let message: String
    }

    /// The printer of the standard output, which writes the messages still waiting when the process exits.
    static let standardOutput: LogPrinter = {
        let printer = LogPrinter { text in
            print(text, terminator: "")
            // Unless it's a terminal, the standard output may keep what's printed for later.
            fflush(nil)
        }
        atexit {
            LogPrinter.standardOutput.flush()
        }
        return printer
    }()

    /// The label of the printer's own messages.
    static let label = "SDLogger"

    /// The most messages that wait to be written; further ones are dropped, except critical ones.
    let capacity: Int

    /// Writes text, made of whole lines, to the output.
    private let write: @Sendable (String) -> Void
    /// The queue that writes, one batch at a time.
    private let queue = DispatchQueue(label: "SwiftDuet.SDLogger", qos: .utility)
    /// Guards the properties below.
    private let lock = NSLock()
    /// The messages waiting to be written, in the order in which they were logged.
    private var waiting: [Entry] = []
    /// How many messages were dropped since the last were taken to be written.
    private var dropped = 0
    /// When the first of those was dropped.
    private var firstDropDate: Date?
    /// Whether the queue is going to write what's waiting.
    private var isWriteScheduled = false

    /// Creates a printer that writes its text with a function.
    ///
    /// - Parameters:
    ///   - capacity: The most messages that wait to be written.
    ///   - write: Writes text, made of whole lines, to the output, on the printer's queue.
    init(capacity: Int = 10000, write: @escaping @Sendable (String) -> Void) {
        self.capacity = max(capacity, 0)
        self.write = write
    }

    /// Adds a message to those waiting, and has the queue write them; a critical message waits until it's written.
    ///
    /// When the buffer is full, a message that isn't critical is dropped and counted. A critical one is added anyway,
    /// after the count of those dropped before it.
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

    /// Waits until the messages logged so far are written.
    ///
    /// It must not be called from the printer's own queue, which would wait for itself.
    func flush() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            writeWaiting()
        }
    }

    /// Writes the messages waiting, followed by the count of those dropped, if any. It runs on the queue.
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

    /// A warning that counts the messages dropped, which it then forgets, or `nil` if none were. Call it with the lock.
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

    /// The line of a message: when it was logged, in ISO 8601 with milliseconds, the logger's label, the level and the
    /// message, ended by a line feed.
    ///
    /// For example, `2026-12-02T11:15:30.500+0100 [com.example.Clicker.Counter] warning: The counter overflowed`.
    ///
    /// - Parameters:
    ///   - entry: The message.
    ///   - timeZone: The time zone of the date.
    /// - Returns: The line.
    static func line(for entry: Entry, timeZone: TimeZone) -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: timeZone)
        return "\(entry.date.formatted(style)) [\(entry.label)] \(entry.level): \(entry.message)\n"
    }
}
