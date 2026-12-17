import Foundation

// MARK: - UserSetting

/// Typed value stored in ``UserSettings`` (`Bool`, `Int`, finite `Double`, `String`, `[String]`, or `Data`).
///
/// Maps cleanly to native platform representations (`UserDefaults` property lists on macOS, Registry values on Windows,
/// and JSON on Linux) and conforms to standard literal protocols for ergonomic reads and writes:
///
/// ```swift
/// let settings = Desktop.shared.userSettings
/// settings["showConfirmDialog"] = false
/// settings["zoom"] = 1.25
/// settings["recentProjects"] = ["Clicker", "DuetPaint"]
///
/// if settings["showConfirmDialog"] != false {
///     // Ask before closing.
/// }
/// let zoom = settings["zoom"]?.double ?? 1
/// ```
///
/// Always read numeric settings via ``int`` or ``double``, which convert across integer, floating-point, and string
/// representations: Linux JSON stores whole `Double` numbers as integers, and Windows Registry stores `Double` values
/// as strings. Numeric equality treats equal values across `.int` and `.double` as equal (`.int(1) == .double(1)`),
/// whereas `.string` does not compare equal to numeric cases—so always compare via ``double`` (e.g.
/// `settings["zoom"]?.double == 1.25`).
///
/// Floating-point values must be finite (`NaN` and infinities trigger a programming error).
public enum UserSetting: Sendable, Equatable {
    /// Boolean value.
    case bool(Bool)

    /// Integer value.
    case int(Int)

    /// Finite floating-point value.
    case double(Double)

    /// String value.
    case string(String)

    /// Array of strings.
    case strings([String])

    /// Raw binary data.
    case data(Data)

    // MARK: Values

    /// Boolean value if stored as ``bool(_:)``, or `nil` otherwise.
    public var bool: Bool? {
        switch self {
        case let .bool(value):
            value
        default:
            nil
        }
    }

    /// Integer value, converting exact whole `Double` values and numeric string representations (such as `"42"` or
    /// `"2.0"`), or `nil` if non-integral or non-numeric.
    public var int: Int? {
        switch self {
        case let .int(value):
            value
        case let .double(value):
            Int(exactly: value)
        case let .string(text):
            Int(text) ?? Self.number(text).flatMap { Int(exactly: $0) }
        default:
            nil
        }
    }

    /// Finite `Double` value, converting integer values and finite numeric string representations (such as `"1.25"` or
    /// `"1e-07"` as stored on Windows), or `nil` if non-numeric.
    public var double: Double? {
        switch self {
        case let .int(value):
            Double(value)
        case let .double(value):
            value
        case let .string(text):
            Self.number(text)
        default:
            nil
        }
    }

    /// String value if stored as ``string(_:)``, or `nil` otherwise.
    public var string: String? {
        switch self {
        case let .string(value):
            value
        default:
            nil
        }
    }

    /// The list of texts, or `nil` if the setting isn't a list of texts.
    public var strings: [String]? {
        switch self {
        case let .strings(value):
            value
        default:
            nil
        }
    }

    /// The bytes, or `nil` if the setting isn't bytes.
    public var data: Data? {
        switch self {
        case let .data(value):
            value
        default:
            nil
        }
    }

    /// Parses a finite `Double` from Swift's string representation, or returns `nil` if invalid.
    private static func number(_ text: String) -> Double? {
        Double(text).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Whether the setting can be stored (`Double` values must be finite).
    var isStorable: Bool {
        switch self {
        case let .double(value):
            value.isFinite
        default:
            true
        }
    }

    // MARK: Equality

    /// Returns whether two settings are equal (matching case and value, or numerically equal numbers).
    ///
    /// - Parameters:
    ///   - lhs: A setting to compare.
    ///   - rhs: Another setting to compare.
    /// - Returns: `true` if the settings are equal.
    public static func == (lhs: UserSetting, rhs: UserSetting) -> Bool {
        switch (lhs, rhs) {
        case let (.bool(a), .bool(b)):
            a == b
        case let (.int(a), .int(b)):
            a == b
        case let (.double(a), .double(b)):
            a == b
        case let (.int(a), .double(b)), let (.double(b), .int(a)):
            Int(exactly: b) == a
        case let (.string(a), .string(b)):
            a == b
        case let (.strings(a), .strings(b)):
            a == b
        case let (.data(a), .data(b)):
            a == b
        default:
            false
        }
    }
}

// MARK: - UserSetting + Literals

extension UserSetting: ExpressibleByBooleanLiteral {
    /// Creates a Boolean setting from a literal, such as `false`.
    ///
    /// - Parameter value: The Boolean value.
    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}

extension UserSetting: ExpressibleByIntegerLiteral {
    /// Creates an integer setting from a literal, such as `3`.
    ///
    /// - Parameter value: The integer.
    public init(integerLiteral value: Int) {
        self = .int(value)
    }
}

extension UserSetting: ExpressibleByFloatLiteral {
    /// Creates a floating-point setting from a literal, such as `1.25`.
    ///
    /// - Parameter value: The number.
    public init(floatLiteral value: Double) {
        self = .double(value)
    }
}

extension UserSetting: ExpressibleByStringLiteral {
    /// Creates a text setting from a literal, such as `"Dark"`.
    ///
    /// - Parameter value: The text.
    public init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension UserSetting: ExpressibleByArrayLiteral {
    /// Creates a setting that is a list of texts from a literal, such as `["Clicker", "DuetPaint"]`.
    ///
    /// - Parameter elements: The texts.
    public init(arrayLiteral elements: String...) {
        self = .strings(elements)
    }
}
