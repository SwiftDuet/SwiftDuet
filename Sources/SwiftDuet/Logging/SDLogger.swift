import Foundation
#if canImport(os)
    import os
#elseif WithAppleSwiftLog
    import Logging
#endif

// MARK: - SDLogger

/// Platform-independent logging interface routed to the host platform's logging backend.
///
/// Each logger pairs a `subsystem` (the application or library) with a `category` (a specific component):
///
/// ```swift
/// let logger = SDLogger(subsystem: "com.example.Clicker", category: "Counter")
///
/// logger.info("The counter starts at \(count)")
/// logger.warning("\(url.lastPathComponent) can't be read: \(error)")
/// ```
///
/// Messages are written to the logger's configured ``sinks`` (defaulting to ``SDLoggerSink/console``):
///
/// ```swift
/// let logger = SDLogger(
///     subsystem: "com.example.Clicker",
///     category: "Counter",
///     sinks: [.console, .file(logsFolder.appending(path: "Clicker.log"))]
/// )
/// ```
///
/// The ``SDLoggerSink/console`` sink selects the active ``destination`` at build time in this priority order:
///
/// 1. **Apple platforms**: Apple's unified system log via `os.Logger`, visible in Console, Xcode, and `log stream`
/// (e.g. `log stream --level debug --predicate 'subsystem == "SwiftDuet"'`).
/// 2. **Other platforms with `WithAppleSwiftLog` enabled**: `swift-log` (disabled by default; enable via
///    `.package(path: "../SwiftDuet", traits: [.defaults, "WithAppleSwiftLog"])`). Configure its handler via
///    `LoggingSystem.bootstrap(_:)` in `main` before creating any logger.
/// 3. **Fallback**: Standard output, written sequentially on a dedicated queue (blocking only on ``Level/critical`` or
/// process exit).
///
/// Messages below ``minimumLevel`` are short-circuited via `@autoclosure` without evaluation. Backends may apply
/// further filtering (for example, Apple's system log discards debug messages unless streamed).
///
/// - Important: Message strings are logged as public text across all platforms without privacy redaction. Never log
/// personal or sensitive information.
///
/// `SDLogger` is `Sendable` and safe to share across threads and tasks.
public struct SDLogger: Sendable {
    /// Application or library identifier, such as `com.example.Clicker`.
    public let subsystem: String

    /// Component identifier within the subsystem, such as `Counter`.
    public let category: String

    /// Minimum severity threshold written by this logger.
    ///
    /// Less severe messages are discarded without evaluation. Defaults to ``defaultMinimumLevel``.
    public var minimumLevel: Level

    /// Default minimum log level: ``Level/debug`` in debug builds and ``Level/info`` in release builds.
    public static var defaultMinimumLevel: Level {
        #if DEBUG
            .debug
        #else
            .info
        #endif
    }

    /// Destinations where this logger writes its messages. Defaults to ``SDLoggerSink/console``.
    public let sinks: [SDLoggerSink]

    /// Console logging backend selected at build time for ``SDLoggerSink/console`` based on platform and package
    /// traits.
    public var destination: Destination {
        #if canImport(os)
            .systemLog
        #elseif WithAppleSwiftLog
            .swiftLog
        #else
            .standardOutput
        #endif
    }

    /// Combined label used by swift-log and standard output (`"<subsystem>.<category>"`).
    let label: String

    /// Underlying backends corresponding to ``sinks``, in the same order.
    private let outputs: [Sink]

    /// Creates a logger for an application or library component.
    ///
    /// ```swift
    /// let logger = SDLogger(subsystem: "com.example.Clicker", category: "Counter")
    /// var verbose = SDLogger(subsystem: "com.example.Clicker", category: "Sync", minimumLevel: .trace)
    /// let collected = SDLogger(subsystem: "com.example.Clicker", category: "Sync", sinks: [.file(logFile)])
    /// ```
    ///
    /// - Parameters:
    ///   - subsystem: Application or library identifier (reverse-DNS recommended, such as `com.example.Clicker`).
    ///   - category: Component name within the subsystem, such as `Counter` or `Network`.
    ///   - minimumLevel: Minimum severity level written by this logger. Defaults to ``defaultMinimumLevel``.
    ///   - sinks: Destinations where the logger writes each message (``SDLoggerSink/console``,
    /// ``SDLoggerSink/file(_:)``, or ``SDLoggerSink/array(_:)``). Defaults to `[.console]`. Pass an empty array to
    /// discard all messages.
    public init(
        subsystem: String,
        category: String,
        minimumLevel: Level = SDLogger.defaultMinimumLevel,
        sinks: [SDLoggerSink] = [.console]
    ) {
        let label = Self.label(subsystem: subsystem, category: category)
        var outputs: [Sink] = []
        for sink in sinks {
            switch sink {
            case .console:
                #if canImport(os)
                    outputs.append(.systemLog(os.Logger(subsystem: subsystem, category: category)))
                #elseif WithAppleSwiftLog
                    outputs.append(.swiftLog(Logging.Logger(label: label)))
                #else
                    outputs.append(.printer(.standardOutput))
                #endif
            case let .file(url):
                outputs.append(.printer(.file(at: url)))
            case let .array(log):
                outputs.append(.array(log))
            }
        }
        self.init(
            subsystem: subsystem,
            category: category,
            minimumLevel: minimumLevel,
            label: label,
            sinks: sinks,
            outputs: outputs
        )
    }

    /// Creates a logger using an explicit backend (intended for testing).
    init(subsystem: String, category: String, minimumLevel: Level, sink: Sink) {
        let label = Self.label(subsystem: subsystem, category: category)
        self.init(
            subsystem: subsystem,
            category: category,
            minimumLevel: minimumLevel,
            label: label,
            sinks: [.console],
            outputs: [sink]
        )
    }

    /// Creates a logger from its resolved properties and output backends.
    private init(
        subsystem: String,
        category: String,
        minimumLevel: Level,
        label: String,
        sinks: [SDLoggerSink],
        outputs: [Sink]
    ) {
        self.subsystem = subsystem
        self.category = category
        self.minimumLevel = minimumLevel
        self.label = label
        self.sinks = sinks
        self.outputs = outputs
    }

    /// Builds the combined logger label `"<subsystem>.<category>"`, omitting the dot when `category` is empty.
    static func label(subsystem: String, category: String) -> String {
        category.isEmpty ? subsystem : "\(subsystem).\(category)"
    }

    // MARK: Logging

    /// Logs a message at the given severity level if it meets ``minimumLevel``.
    ///
    /// Prefer the level-specific helpers (such as ``info(_:file:function:line:)``) unless choosing the level at
    /// runtime:
    ///
    /// ```swift
    /// logger.log(level: response.isSuccess ? .info : .warning, "\(request) answered \(response.status)")
    /// ```
    ///
    /// - Parameters:
    ///   - level: Severity level of the message.
    ///   - message: Message autoclosure, evaluated only if `level >= minimumLevel`.
    ///   - file: Calling file identifier for `swift-log` (defaults to `#fileID`).
    ///   - function: Calling function identifier for `swift-log` (defaults to `#function`).
    ///   - line: Calling line number for `swift-log` (defaults to `#line`).
    public func log(
        level: Level,
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        guard level >= minimumLevel, !outputs.isEmpty else {
            return
        }
        let text = message()
        let date = Date()
        for output in outputs {
            switch output {
            #if canImport(os)
                case let .systemLog(logger):
                    logger.log(level: level.systemLogType, "\(text, privacy: .public)")
            #elseif WithAppleSwiftLog
                case let .swiftLog(logger):
                    logger.log(level: level.swiftLogLevel, "\(text)", file: file, function: function, line: line)
            #endif
            case let .printer(printer):
                printer.enqueue(LogPrinter.Entry(date: date, level: level, label: label, message: text))
            case let .array(log):
                log.append(
                    SDLoggerLogEntry(date: date, level: level, subsystem: subsystem, category: category, message: text)
                )
            }
        }
    }

    /// Logs fine-grained execution details when ``minimumLevel`` is ``Level/trace``.
    ///
    /// - Parameters:
    ///   - message: Message autoclosure, evaluated only if logged.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
    public func trace(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .trace, message(), file: file, function: function, line: line)
    }

    /// Logs developer diagnostic information when ``minimumLevel`` is ``Level/debug`` or lower.
    ///
    /// - Parameters:
    ///   - message: Message autoclosure, evaluated only if logged.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
    public func debug(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .debug, message(), file: file, function: function, line: line)
    }

    /// Logs routine operational information when ``minimumLevel`` is ``Level/info`` or lower.
    ///
    /// - Parameters:
    ///   - message: Message autoclosure, evaluated only if logged.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
    public func info(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .info, message(), file: file, function: function, line: line)
    }

    /// Logs normal but notable events when ``minimumLevel`` is ``Level/notice`` or lower.
    ///
    /// - Parameters:
    ///   - message: Message autoclosure, evaluated only if logged.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
    public func notice(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .notice, message(), file: file, function: function, line: line)
    }

    /// Logs unexpected recoverable conditions when ``minimumLevel`` is ``Level/warning`` or lower.
    ///
    /// - Parameters:
    ///   - message: Message autoclosure, evaluated only if logged.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
    public func warning(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .warning, message(), file: file, function: function, line: line)
    }

    /// Logs operation-level errors when ``minimumLevel`` is ``Level/error`` or lower.
    ///
    /// - Parameters:
    ///   - message: Message autoclosure, evaluated only if logged.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
    public func error(
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        log(level: .error, message(), file: file, function: function, line: line)
    }

    /// Logs unrecoverable errors after which the application cannot continue.
    ///
    /// Always logged regardless of ``minimumLevel``. On standard output and in files, flushes synchronously together
    /// with all earlier buffered messages before returning so nothing is lost if the process terminates immediately.
    ///
    /// - Parameters:
    ///   - message: Message to log.
    ///   - file: Calling file identifier for `swift-log`.
    ///   - function: Calling function identifier for `swift-log`.
    ///   - line: Calling line number for `swift-log`.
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
    /// Backend where a logger writes its messages, chosen by platform and package traits.
    enum Destination: Sendable, Hashable {
        /// Apple's unified system log via `os.Logger` on Apple platforms.
        case systemLog

        /// `swift-log` via a `Logger` routed to the application's configured handler when the `WithAppleSwiftLog` trait
        /// is enabled.
        case swiftLog

        /// Standard output via a dedicated serial queue (default on non-Apple platforms unless `WithAppleSwiftLog` is
        /// enabled).
        case standardOutput
    }
}

// MARK: - SDLogger + Sink

extension SDLogger {
    /// Underlying log sink.
    enum Sink: Sendable {
        #if canImport(os)
            /// Apple unified system log.
            case systemLog(os.Logger)
        #elseif WithAppleSwiftLog
            /// `swift-log` with the application's configured handler.
            case swiftLog(Logging.Logger)
        #endif

        /// Asynchronous line printer (used for standard output and files).
        case printer(LogPrinter)

        /// In-memory log array, appended synchronously on the calling thread.
        case array(SDLoggerLogArray)
    }
}

// MARK: - SDLogger + SwiftDuet

extension SDLogger {
    /// Internal logger for SwiftDuet framework diagnostics (`subsystem: "SwiftDuet"`, `category: "Framework"`).
    static let swiftDuet = SDLogger(subsystem: "SwiftDuet", category: "Framework")
}

#if canImport(os)

    // MARK: - SDLogger.Level + OSLogType

    fileprivate extension SDLogger.Level {
        /// Maps `SDLogger.Level` to `OSLogType` (combining `trace`/`debug` into `.debug`, `warning`/`error` into
        /// `.error`, and `critical` into `.fault`).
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
        /// Corresponding `swift-log` severity level.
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
