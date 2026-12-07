import Foundation

// MARK: - UserSetting

/// A value of the user's settings: a Boolean, a number, a text, a list of texts or bytes.
///
/// These are the values that every platform's store keeps as one of its own types: the property lists of macOS's user
/// defaults, the registry's values on Windows and JSON on Linux. Each has a literal, so you rarely name a case:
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
/// Each case has a property of the same name that returns its value, or `nil` for another case. Read numbers through
/// ``int`` and ``double``, which accept both kinds of number, and their texts: Linux's JSON file writes a whole
/// `Double`
/// without a fraction, so it reads back as an ``int(_:)``, and Windows's registry keeps a `Double` as its text, so it
/// reads back as a ``string(_:)``. For the first reason, a number equals another of the other kind with the same value:
/// `.int(1) == .double(1)`. A text never equals a number, so compare a `Double` that may have been saved on Windows
/// through ``double``: `settings["zoom"]?.double == 1.25`.
///
/// A `Double` must be finite: storing `NaN` or an infinity is a programming error, as it is in JSON.
public enum UserSetting: Sendable, Equatable {
    /// A Boolean value.
    case bool(Bool)

    /// An integer.
    case int(Int)

    /// A floating-point number, which must be finite.
    case double(Double)

    /// A text.
    case string(String)

    /// A list of texts.
    case strings([String])

    /// Bytes.
    case data(Data)

    // MARK: Values

    /// The Boolean value, or `nil` if the setting isn't a Boolean.
    public var bool: Bool? {
        switch self {
        case let .bool(value):
            value
        default:
            nil
        }
    }

    /// The integer, or `nil` if the setting isn't a whole number that fits in `Int`.
    ///
    /// A `Double` is converted if it has no fraction, and a text if it's such a number as Swift writes it, such as
    /// `"42"` or `"2.0"`.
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

    /// The number, or `nil` if the setting isn't a number.
    ///
    /// An integer is converted, to the nearest `Double` if it has more digits than one can hold, and so is a text that
    /// is a finite number as Swift writes it, such as `"1.25"` or `"1e-07"`, as Windows keeps a `Double`.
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

    /// The text, or `nil` if the setting isn't a text.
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

    /// The finite number of a text, as Swift writes it, or `nil` if it isn't one.
    private static func number(_ text: String) -> Double? {
        Double(text).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Whether the value can be stored: a `Double` must be finite.
    var isStorable: Bool {
        switch self {
        case let .double(value):
            value.isFinite
        default:
            true
        }
    }

    // MARK: Equality

    /// Returns whether two settings are equal: of the same case with equal values, or numbers with the same value.
    ///
    /// - Parameters:
    ///   - lhs: A setting.
    ///   - rhs: Another setting.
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
