import Foundation
#if canImport(os)
    import os
#elseif WithAppleSwiftLog
    import Logging
#endif

// MARK: - SDLogger

/// Writes an application's messages to the log of the platform it runs on.
///
/// A logger has a subsystem, which names the application or the library that logs, and a category, which names a part
/// of it. Create a logger for each part whose messages you want to tell apart, and keep it:
///
/// ```swift
/// let logger = SDLogger(subsystem: "com.example.Clicker", category: "Counter")
///
/// logger.info("The counter starts at \(count)")
/// logger.warning("\(url.lastPathComponent) can't be read: \(error)")
/// ```
///
/// Where the messages go is decided when SwiftDuet is built, in this order, and ``destination`` says which:
///
/// 1. On Apple's platforms, Apple's system log, through `os.Logger`. Console, the `log` command and Xcode's console
/// show the messages, by subsystem and category: `log stream --level debug --predicate 'subsystem == "SwiftDuet"'`
/// follows SwiftDuet's own.
/// 2. Elsewhere, with SwiftDuet's `WithAppleSwiftLog` trait, which is optional and not enabled by default, Apple's
/// swift-log. The application chooses its handler with `LoggingSystem.bootstrap(_:)`, at the start of `main`, before
/// any logger is created, as swift-log asks; without one, swift-log writes to the standard error. An application
/// enables the trait by naming it in its manifest:
///    `.package(path: "../SwiftDuet", traits: ["WithAppleSwiftLog"])`.
/// 3. Otherwise, the standard output. The messages are written in the order in which they were logged, by a queue of
/// their own, so logging never waits for the output, except for a ``Level/critical`` message, which is written before
/// ``critical(_:file:function:line:)`` returns. Those still waiting when the process exits are written then.
///
/// Messages less severe than ``minimumLevel`` are discarded before they're built: the message is an expression that is
/// evaluated only if it's written, so an expensive one costs nothing when its level is off. The destination may discard
/// more of them: Apple's system log keeps debug messages only while a tool streams them, and swift-log's handler has a
/// level of its own.
///
/// Messages are public: on Apple's platforms, the system log shows them whole, without redacting what they interpolate,
/// as the other destinations do. Keep personal information out of them.
///
/// `SDLogger` is a `Sendable` value, which any thread or task can use.
public struct SDLogger: Sendable {
    /// The application or the library that logs, such as `com.example.Clicker`.
    public let subsystem: String

    /// The part of the subsystem that logs, such as `Counter`.
    public let category: String

    /// The least severe level that the logger writes.
    ///
    /// Messages less severe are discarded without being built. The default is ``defaultMinimumLevel``.
    public var minimumLevel: Level

    /// The least severe level that a logger writes unless it's created with another: ``Level/debug`` in debug builds,
    /// and ``Level/info`` in release builds.
    public static var defaultMinimumLevel: Level {
        #if DEBUG
            .debug
        #else
            .info
        #endif
    }

    /// Where the logger writes its messages.
    public var destination: Destination {
        switch sink {
        #if canImport(os)
            case .systemLog:
                .systemLog
        #elseif WithAppleSwiftLog
            case .swiftLog:
                .swiftLog
        #endif
        case .printer:
            .standardOutput
        }
    }

    /// The name of the logger in swift-log and on the standard output: the subsystem and the category, separated by a
    /// full stop.
    let label: String

    /// What writes the messages.
    private let sink: Sink

    /// Creates a logger for a part of an application or a library.
    ///
    /// ```swift
    /// let logger = SDLogger(subsystem: "com.example.Clicker", category: "Counter")
    /// var verbose = SDLogger(subsystem: "com.example.Clicker", category: "Sync", minimumLevel: .trace)
    /// ```
    ///
    /// - Parameters:
    ///   - subsystem: The application or the library that logs. Apple recommends a reverse DNS name, such as
    ///     `com.example.Clicker`.
    ///   - category: The part of the subsystem that logs, such as `Counter` or `Network`.
    ///   - minimumLevel: The least severe level that the logger writes. The default is ``defaultMinimumLevel``.
    public init(subsystem: String, category: String, minimumLevel: Level = SDLogger.defaultMinimumLevel) {
        let label = Self.label(subsystem: subsystem, category: category)
        #if canImport(os)
            let sink = Sink.systemLog(os.Logger(subsystem: subsystem, category: category))
        #elseif WithAppleSwiftLog
            let sink = Sink.swiftLog(Logging.Logger(label: label))
        #else
            let sink = Sink.printer(.standardOutput)
        #endif
        self.init(subsystem: subsystem, category: category, minimumLevel: minimumLevel, label: label, sink: sink)
    }

    /// Creates a logger that writes with a sink of its own, which tests choose.
    init(subsystem: String, category: String, minimumLevel: Level, sink: Sink) {
        let label = Self.label(subsystem: subsystem, category: category)
        self.init(subsystem: subsystem, category: category, minimumLevel: minimumLevel, label: label, sink: sink)
    }

    /// Creates a logger from all its parts.
    private init(subsystem: String, category: String, minimumLevel: Level, label: String, sink: Sink) {
        self.subsystem = subsystem
        self.category = category
        self.minimumLevel = minimumLevel
        self.label = label
        self.sink = sink
    }

    /// The label of a logger: the subsystem and the category, separated by a full stop, or the subsystem alone if the
    /// category is empty.
    private static func label(subsystem: String, category: String) -> String {
        category.isEmpty ? subsystem : "\(subsystem).\(category)"
    }

    // MARK: Logging

    /// Writes a message at a level, if the level is at least ``minimumLevel``.
    ///
    /// The methods named after the levels, such as ``info(_:file:function:line:)``, are shorter ways to call it. Use
    /// this one when the level is decided as the code runs:
    ///
    /// ```swift
    /// logger.log(level: response.isSuccess ? .info : .warning, "\(request) answered \(response.status)")
    /// ```
    ///
    /// - Parameters:
    ///   - level: How severe the message is.
    ///   - message: The message, which is evaluated only if `level` is at least ``minimumLevel``.
    ///   - file: The file that logs, for swift-log. There's no need to pass it, as it defaults to `#fileID`.
    ///   - function: The function that logs, for swift-log. There's no need to pass it, as it defaults to `#function`.
    ///   - line: The line that logs, for swift-log. There's no need to pass it, as it defaults to `#line`.
    public func log(
        level: Level,
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        guard level >= minimumLevel else {
            return
        }
        switch sink {
        #if canImport(os)
            case let .systemLog(logger):
                let text = message()
                logger.log(level: level.systemLogType, "\(text, privacy: .public)")
        #elseif WithAppleSwiftLog
            case let .swiftLog(logger):
                logger.log(level: level.swiftLogLevel, "\(message())", file: file, function: function, line: line)
        #endif
        case let .printer(printer):
            printer.enqueue(LogPrinter.Entry(date: Date(), level: level, label: label, message: message()))
        }
    }

    /// Writes a message that follows the code step by step, if ``minimumLevel`` is ``Level/trace``.
    ///
    /// - Parameters:
    ///   - message: The message, which is evaluated only if it's written.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func trace(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .trace, message(), file: file, function: function, line: line)
    }

    /// Writes a message for developers, while they debug, if ``minimumLevel`` is ``Level/debug`` or lower.
    ///
    /// - Parameters:
    ///   - message: The message, which is evaluated only if it's written.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func debug(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .debug, message(), file: file, function: function, line: line)
    }

    /// Writes a message about what the application does, if ``minimumLevel`` is ``Level/info`` or lower.
    ///
    /// - Parameters:
    ///   - message: The message, which is evaluated only if it's written.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func info(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .info, message(), file: file, function: function, line: line)
    }

    /// Writes a message about something normal that deserves attention, if ``minimumLevel`` is ``Level/notice`` or
    /// lower.
    ///
    /// - Parameters:
    ///   - message: The message, which is evaluated only if it's written.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func notice(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .notice, message(), file: file, function: function, line: line)
    }

    /// Writes a message about something unexpected that the application handles, if ``minimumLevel`` is
    /// ``Level/warning`` or lower.
    ///
    /// - Parameters:
    ///   - message: The message, which is evaluated only if it's written.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func warning(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .warning, message(), file: file, function: function, line: line)
    }

    /// Writes a message about an error that stops an operation, but not the application, if ``minimumLevel`` is
    /// ``Level/error`` or lower.
    ///
    /// - Parameters:
    ///   - message: The message, which is evaluated only if it's written.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func error(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .error, message(), file: file, function: function, line: line)
    }

    /// Writes a message about an error that the application can't carry on after.
    ///
    /// Critical messages are always written, whatever ``minimumLevel`` is. On the standard output, the message is
    /// written before the method returns, with those logged before it, so it isn't lost if the process ends next.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - file: The file that logs, for swift-log. There's no need to pass it.
    ///   - function: The function that logs, for swift-log. There's no need to pass it.
    ///   - line: The line that logs, for swift-log. There's no need to pass it.
    public func critical(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .critical, message(), file: file, function: function, line: line)
    }
}

// MARK: - SDLogger + Destination

public extension SDLogger {
    /// Where a logger writes its messages, which depends on the platform and on SwiftDuet's traits.
    enum Destination: Sendable, Hashable {
        /// Apple's system log, through `os.Logger`, on Apple's platforms.
        case systemLog

        /// Apple's swift-log, through a `Logger` whose handler the application chooses, on the other platforms with
        /// SwiftDuet's `WithAppleSwiftLog` trait.
        case swiftLog

        /// The standard output, written by a queue of its own, on the other platforms without the trait, which is the case unless the application enables it.
        case standardOutput
    }
}

// MARK: - SDLogger + Sink

extension SDLogger {
    /// What writes a logger's messages.
    enum Sink: Sendable {
        #if canImport(os)
            /// Apple's system log.
            case systemLog(os.Logger)
        #elseif WithAppleSwiftLog
            /// swift-log, with the handler that the application chose.
            case swiftLog(Logging.Logger)
        #endif

        /// A printer, which writes lines of text: the standard output's, or one of the tests'.
        case printer(LogPrinter)
    }
}

// MARK: - SDLogger + SwiftDuet

extension SDLogger {
    /// SwiftDuet's own logger, for the messages of the framework, with the subsystem `SwiftDuet` and the category
    /// `Framework`.
    static let swiftDuet = SDLogger(subsystem: "SwiftDuet", category: "Framework")
}

#if canImport(os)

    // MARK: - SDLogger.Level + OSLogType

    fileprivate extension SDLogger.Level {
        /// The level's type in Apple's system log, which has fewer: a trace is a debug message, a warning an error, and
        /// a critical message a fault.
        var systemLogType: OSLogType {
            switch self {
            case .trace, .debug:
                .debug
            case .info:
                .info
            case .notice:
                .default
            case .warning, .error:
                .error
            case .critical:
                .fault
            }
        }
    }

#elseif WithAppleSwiftLog

    // MARK: - SDLogger.Level + Logging.Logger.Level

    fileprivate extension SDLogger.Level {
        /// The same level in swift-log.
        var swiftLogLevel: Logging.Logger.Level {
            switch self {
            case .trace:
                .trace
            case .debug:
                .debug
            case .info:
                .info
            case .notice:
                .notice
            case .warning:
                .warning
            case .error:
                .error
            case .critical:
                .critical
            }
        }
    }
#endif
