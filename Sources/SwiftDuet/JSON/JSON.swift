import Foundation

// MARK: - JSON

/// JSON serialization helpers for the JavaScript bridge (section 6 of the design).
///
/// Configures `JSONEncoder` and `JSONDecoder` with SwiftDuet's conventions:
///
/// - `NaN` and non-finite floating-point values fail encoding cleanly (logged as programming errors and omitted);
/// - integers beyond ±(2^53 − 1), which JavaScript may change, are programming errors that debug builds look for;
/// - dates use ISO 8601 strings with millisecond precision.
enum JSON {
    /// Returns an encoder configured for outgoing bridge JSON with sorted keys and millisecond ISO 8601 dates.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(JSONDates.format(date))
        }
        return encoder
    }

    /// Returns a decoder configured for incoming bridge JSON accepting dates with or without fractional seconds.
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = JSONDates.parse(text) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Expected an ISO 8601 date, but found '\(text)'."
                )
            }
            return date
        }
        return decoder
    }

    /// Encodes `value` to a JSON string, logging a programming error and returning `nil` on failure.
    ///
    /// Debug builds also refuse a value with a ``LargeInteger``. Release builds don't look for one, which takes time in
    /// every message, and send the value as it is.
    ///
    /// - Parameter subject: Label identifying the value in error messages (such as `"property 'count' of Clicker"`).
    /// - Returns: The encoded JSON string, or `nil` if encoding failed.
    static func encode(_ value: some Encodable, with encoder: JSONEncoder, subject: String) -> String? {
        do {
            let json = try encoder.encode(value)
            #if DEBUG
                if let integer = LargeInteger.all(in: json).first {
                    // The JSON up to the integer, whose end shows its key.
                    let text = String(decoding: json[..<integer.range.upperBound], as: UTF8.self)
                    let excerpt = text.count > 80 ? "…\(text.suffix(80))" : text
                    programmingError("\(subject) may change in the page: \(integer). JSON: \(excerpt)")
                    return nil
                }
            #endif
            return String(decoding: json, as: UTF8.self)
        }
        catch {
            programmingError("\(subject) cannot be represented in JSON: \(ErrorText.describe(error))")
            return nil
        }
    }

    /// Encodes `text` as a quoted JSON string literal.
    static func string(_ text: String, with encoder: JSONEncoder) -> String {
        // Encoding a `String` never fails.
        (try? String(decoding: encoder.encode(text), as: UTF8.self)) ?? "\"\""
    }
}

// MARK: - JSONDates

/// ISO 8601 date formatting matching JavaScript's `JSON.stringify` (`2026-11-23T10:00:00.000Z`).
///
/// Uses a custom format style because `JSONEncoder.DateEncodingStrategy.iso8601` omits milliseconds.
enum JSONDates {
    private static let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let withoutFraction = Date.ISO8601FormatStyle()

    /// Formats `date` with millisecond precision so no precision is lost across the Swift/JavaScript boundary.
    static func format(_ date: Date) -> String {
        date.formatted(withFraction)
    }

    /// Parses an ISO 8601 date string with or without fractional seconds.
    static func parse(_ text: String) -> Date? {
        (try? withFraction.parse(text)) ?? (try? withoutFraction.parse(text))
    }
}

// MARK: - CodingPath

enum CodingPath {
    /// Formats a coding key path cleanly, such as `model.items[3].id`.
    static func describe(_ path: [any CodingKey]) -> String {
        var text = ""
        for key in path {
            if let index = key.intValue {
                text += "[\(index)]"
            }
            else {
                text += (text.isEmpty ? "" : ".") + key.stringValue
            }
        }
        return text
    }
}
