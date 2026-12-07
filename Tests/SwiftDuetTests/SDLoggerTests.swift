@testable import SwiftDuet
import Dispatch
import Foundation
import Testing
#if !canImport(os) && WithAppleSwiftLog
    import InMemoryLogging
    import Logging
#endif

struct SDLoggerTests {
    // MARK: Levels

    @Test func levelsGoFromTheLeastSevereToTheMost() {
        let levels = SDLogger.Level.allCases
        #expect(levels.sorted() == levels)
        #expect(levels.map(\.description) == ["trace", "debug", "info", "notice", "warning", "error", "critical"])
        #expect(SDLogger.Level.warning > .info)
        #expect(SDLogger.Level.trace < .critical)
    }

    @Test func theDefaultMinimumLevelFollowsTheBuild() {
        #if DEBUG
            #expect(SDLogger.defaultMinimumLevel == .debug)
        #else
            #expect(SDLogger.defaultMinimumLevel == .info)
        #endif
        #expect(SDLogger(subsystem: "com.example.Tests", category: "Level").minimumLevel == SDLogger
            .defaultMinimumLevel)
    }

    // MARK: Loggers

    @Test func theDestinationIsTheBestThePlatformHas() {
        let logger = SDLogger(subsystem: "com.example.Tests", category: "Destination")
        #if canImport(os)
            #expect(logger.destination == .systemLog)
        #elseif WithAppleSwiftLog
            #expect(logger.destination == .swiftLog)
        #else
            #expect(logger.destination == .standardOutput)
        #endif
    }

    @Test func theLabelJoinsTheSubsystemAndTheCategory() {
        #expect(SDLogger(subsystem: "com.example.Tests", category: "Label").label == "com.example.Tests.Label")
        #expect(SDLogger(subsystem: "com.example.Tests", category: "").label == "com.example.Tests")
    }

    @Test func swiftDuetHasItsOwnLogger() {
        #expect(SDLogger.swiftDuet.subsystem == "SwiftDuet")
        #expect(SDLogger.swiftDuet.category == "Framework")
        #expect(SDLogger.swiftDuet.minimumLevel == SDLogger.defaultMinimumLevel)
    }

    @Test func messagesBelowTheMinimumLevelAreNeitherBuiltNorWritten() {
        let output = Output()
        let printer = LogPrinter(write: output.append)
        let logger = SDLogger(
            subsystem: "com.example.Tests",
            category: "Minimum",
            minimumLevel: .warning,
            sink: .printer(printer)
        )
        var built: [String] = []
        func message(_ text: String) -> String {
            built.append(text)
            return text
        }

        logger.trace(message("trace"))
        logger.debug(message("debug"))
        logger.info(message("info"))
        logger.notice(message("notice"))
        logger.warning(message("warning"))
        logger.error(message("error"))
        logger.critical(message("critical"))
        logger.log(level: .info, message("log info"))
        logger.log(level: .error, message("log error"))
        printer.flush()

        #expect(built == ["warning", "error", "critical", "log error"])
        #expect(output.messages == [
            "[com.example.Tests.Minimum] warning: warning",
            "[com.example.Tests.Minimum] error: error",
            "[com.example.Tests.Minimum] critical: critical",
            "[com.example.Tests.Minimum] error: log error",
        ])
    }

    @Test func theMinimumLevelCanChange() {
        let output = Output()
        let printer = LogPrinter(write: output.append)
        var logger = SDLogger(
            subsystem: "com.example.Tests",
            category: "Change",
            minimumLevel: .info,
            sink: .printer(printer)
        )
        logger.trace("before")
        logger.minimumLevel = .trace
        logger.trace("after")
        printer.flush()
        #expect(output.messages == ["[com.example.Tests.Change] trace: after"])
    }

    // MARK: Printing

    @Test func aLineHasTheDateTheLabelTheLevelAndTheMessage() throws {
        let entry = LogPrinter.Entry(
            date: Date(timeIntervalSince1970: 1_796_206_530.5),
            level: .warning,
            label: "com.example.Clicker.Counter",
            message: "The counter overflowed"
        )
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let oneHourAhead = try #require(TimeZone(secondsFromGMT: 3600))
        #expect(
            LogPrinter.line(for: entry, timeZone: utc)
                == "2026-12-02T10:15:30.500Z [com.example.Clicker.Counter] warning: The counter overflowed\n"
        )
        #expect(
            LogPrinter.line(for: entry, timeZone: oneHourAhead)
                == "2026-12-02T11:15:30.500+0100 [com.example.Clicker.Counter] warning: The counter overflowed\n"
        )
    }

    @Test func messagesAreWrittenInTheOrderInWhichTheyWereLogged() {
        let output = Output()
        let printer = LogPrinter(write: output.append)
        for index in 0 ..< 1000 {
            printer.enqueue(entry("\(index)"))
        }
        printer.flush()
        #expect(output.messages == (0 ..< 1000).map { "[Tests] info: \($0)" })
    }

    @Test func messagesLoggedFromManyThreadsAreAllWrittenWhole() {
        let output = Output()
        let printer = LogPrinter(write: output.append)
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for index in 0 ..< 250 {
                printer.enqueue(entry("\(thread)-\(index)"))
            }
        }
        printer.flush()

        let messages = output.messages
        #expect(messages.count == 2000)
        #expect(Set(messages).count == 2000)
        for thread in 0 ..< 8 {
            // Each thread's messages keep their order.
            let own = messages.filter { $0.hasPrefix("[Tests] info: \(thread)-") }
            #expect(own == (0 ..< 250).map { "[Tests] info: \(thread)-\($0)" })
        }
    }

    @Test func loggingDoesNotWaitForTheOutput() {
        let output = Output()
        let release = DispatchSemaphore(value: 0)
        let printer = LogPrinter { text in
            release.wait()
            output.append(text)
        }
        // The output is blocked, and logging returns anyway.
        printer.enqueue(entry("first"))
        printer.enqueue(entry("second"))
        #expect(output.messages.isEmpty)
        release.signal()
        release.signal()
        printer.flush()
        #expect(output.messages == ["[Tests] info: first", "[Tests] info: second"])
    }

    @Test func aFullBufferDropsMessagesAndCountsThem() {
        let output = Output()
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let printer = LogPrinter(capacity: 2) { text in
            output.append(text)
            if output.texts.count == 1 {
                writing.signal()
                release.wait()
            }
        }
        printer.enqueue(entry("first"))
        // The queue is writing the first message, so the buffer fills up behind it.
        writing.wait()
        for name in ["a", "b", "c", "d", "e"] {
            printer.enqueue(entry(name))
        }
        release.signal()
        printer.flush()

        #expect(output.messages == [
            "[Tests] info: first",
            "[Tests] info: a",
            "[Tests] info: b",
            "[SDLogger] warning: 3 messages were dropped, because they were logged faster than they could be written",
        ])

        // Once the buffer has room, messages are kept again.
        printer.enqueue(entry("f"))
        printer.flush()
        #expect(output.messages.last == "[Tests] info: f")
    }

    @Test func aCriticalMessageIsNeverDroppedAndIsWrittenAtOnce() {
        let output = Output()
        let printer = LogPrinter(capacity: 0, write: output.append)
        printer.enqueue(entry("dropped"))
        printer.enqueue(entry("fatal", level: .critical))

        // Without flushing: a critical message is written before logging returns, after the count of those dropped.
        #expect(output.messages == [
            "[SDLogger] warning: 1 message was dropped, because they were logged faster than they could be written",
            "[Tests] critical: fatal",
        ])
    }

    @Test func flushingWithNothingWaitingWritesNothing() {
        let output = Output()
        let printer = LogPrinter(write: output.append)
        printer.flush()
        #expect(output.texts.isEmpty)
    }

    // MARK: swift-log

    #if !canImport(os) && WithAppleSwiftLog
        @Test func swiftLogReceivesEachLevelAsItsOwn() {
            var handler = InMemoryLogHandler()
            handler.logLevel = .trace
            let swiftLogger = Logging.Logger(label: "com.example.Tests.SwiftLog") { _ in handler }
            let logger = SDLogger(
                subsystem: "com.example.Tests",
                category: "SwiftLog",
                minimumLevel: .trace,
                sink: .swiftLog(swiftLogger)
            )
            for level in SDLogger.Level.allCases {
                logger.log(level: level, "A message at \(level)")
            }
            #expect(handler.entries.map(\.level.rawValue) == SDLogger.Level.allCases.map(\.rawValue))
            #expect(handler.entries.map(\.message.description) == SDLogger.Level.allCases.map { "A message at \($0)" })
        }

        @Test func swiftLogDoesNotReceiveMessagesBelowTheMinimumLevel() {
            var handler = InMemoryLogHandler()
            handler.logLevel = .trace
            let swiftLogger = Logging.Logger(label: "com.example.Tests.SwiftLog") { _ in handler }
            let logger = SDLogger(
                subsystem: "com.example.Tests",
                category: "SwiftLog",
                minimumLevel: .notice,
                sink: .swiftLog(swiftLogger)
            )
            logger.info("left out")
            logger.notice("kept")
            #expect(handler.entries.map(\.message.description) == ["kept"])
        }
    #endif

    // MARK: Helpers

    /// A message at a level, from a logger labelled `Tests`.
    private func entry(_ message: String, level: SDLogger.Level = .info) -> LogPrinter.Entry {
        .init(date: Date(), level: level, label: "Tests", message: message)
    }
}

// MARK: - Output

/// Collects what a printer writes, from its queue.
private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var written: [String] = []

    /// The texts written, one for each time the printer wrote.
    var texts: [String] {
        lock.withLock { written }
    }

    /// The lines written, without their dates, which are the parts before the first space.
    var messages: [String] {
        texts.joined().split(separator: "\n").map { line in
            String(line.drop { $0 != " " }.dropFirst())
        }
    }

    /// Adds a text that the printer wrote.
    func append(_ text: String) {
        lock.withLock {
            written.append(text)
        }
    }
}
