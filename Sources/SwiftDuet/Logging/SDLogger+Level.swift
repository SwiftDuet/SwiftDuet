// MARK: - SDLogger.Level

public extension SDLogger {
    /// How severe a message is.
    ///
    /// The levels are swift-log's, from the least severe, ``trace``, to the most, ``critical``, and they compare by
    /// severity: `.warning > .info`. Apple's system log has fewer, so some share one of its types there:
    ///
    /// | Level | Apple's system log | swift-log |
    /// | --- | --- | --- |
    /// | ``trace`` | debug | trace |
    /// | ``debug`` | debug | debug |
    /// | ``info`` | info | info |
    /// | ``notice`` | default | notice |
    /// | ``warning`` | error | warning |
    /// | ``error`` | error | error |
    /// | ``critical`` | fault | critical |
    ///
    /// On the standard output, each message shows its level's name, which is also its ``description``.
    enum Level: String, Sendable, Hashable, CaseIterable, Comparable, CustomStringConvertible {
        /// Details that follow the code step by step, for tracking a problem down.
        case trace

        /// Information for developers, while they debug.
        case debug

        /// Information about what the application does.
        case info

        /// Something normal that deserves attention, such as a change of configuration.
        case notice

        /// Something unexpected that the application handles.
        case warning

        /// An error that stops an operation, but not the application.
        case error

        /// An error that the application can't carry on after.
        case critical

        /// The level's name, such as `warning`.
        public var description: String {
            rawValue
        }

        /// The level's place in the order of severity, from 0 for ``trace``.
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

        /// Whether a level is less severe than another.
        ///
        /// - Parameters:
        ///   - lhs: A level.
        ///   - rhs: Another level.
        /// - Returns: `true` if `lhs` is less severe than `rhs`.
        public static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.severity < rhs.severity
        }
    }
}
