// MARK: - SDLogger.Level

public extension SDLogger {
    /// Log severity levels matching swift-log (``trace`` to ``critical``), ordered by severity (`.warning > .info`).
    /// Apple's unified log has fewer levels, so multiple levels map to the same system log type:
    ///
    /// | Level | Apple system log | swift-log |
    /// | --- | --- | --- |
    /// | ``trace`` | debug | trace |
    /// | ``debug`` | debug | debug |
    /// | ``info`` | info | info |
    /// | ``notice`` | default | notice |
    /// | ``warning`` | error | warning |
    /// | ``error`` | error | error |
    /// | ``critical`` | fault | critical |
    ///
    /// Standard output prints the level name given by ``description``.
    enum Level: String, Sendable, Hashable, CaseIterable, Comparable, CustomStringConvertible {
        /// Fine-grained execution details for diagnosing issues step by step.
        case trace

        /// Diagnostic information useful during development.
        case debug

        /// Routine operational messages about application behaviour.
        case info

        /// Normal but notable events, such as configuration changes.
        case notice

        /// Unexpected conditions that the application recovers from.
        case warning

        /// Failures that abort an operation without stopping the application.
        case error

        /// Unrecoverable errors after which the application cannot continue.
        case critical

        /// The level's name, such as `warning`.
        public var description: String {
            rawValue
        }

        /// Numeric rank ordered from 0 (``trace``) upwards.
        private var severity: Int {
            switch self {
            case .trace:
                0
            case .debug:
                1
            case .info:
                2
            case .notice:
                3
            case .warning:
                4
            case .error:
                5
            case .critical:
                6
            }
        }

        /// Returns whether one severity level is lower than another.
        ///
        /// - Parameters:
        ///   - lhs: A level to compare.
        ///   - rhs: Another level to compare.
        /// - Returns: `true` if `lhs` is less severe than `rhs`.
        public static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.severity < rhs.severity
        }
    }
}
