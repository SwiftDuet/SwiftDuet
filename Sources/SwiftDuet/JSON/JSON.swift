import Foundation

// MARK: - JSON

/// The JSON exchanged with JavaScript (section 6 of the design).
///
/// Encoding and decoding use the system's `JSONEncoder` and `JSONDecoder`, configured with SwiftDuet's rules:
///
/// - `NaN` and infinities make `JSONEncoder` throw: a programming error, and the value is not sent;
/// - dates are ISO 8601 strings with milliseconds.
enum JSON {
    /// Returns an encoder for JSON sent to JavaScript, with sorted keys and dates with milliseconds.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(JSONDates.format(date))
        }
        return encoder
    }

    /// Returns a decoder for JSON received from JavaScript, which accepts dates with or without fractions.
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

    /// Encodes `value` as JSON text.
    ///
    /// - Parameter subject: What is being encoded, for error messages, such as "property 'count' of Clicker".
    /// - Returns: The JSON text, or `nil` if the value cannot be represented. The programming error has already been
    /// reported.
    static func encode(_ value: some Encodable, with encoder: JSONEncoder, subject: String) -> String? {
        do {
            return try String(decoding: encoder.encode(value), as: UTF8.self)
        }
        catch {
            programmingError("\(subject) cannot be represented in JSON: \(ErrorText.describe(error))")
            return nil
        }
    }

    /// A JSON string with the given contents.
    static func string(_ text: String, with encoder: JSONEncoder) -> String {
        // Encoding a `String` never fails.
        (try? String(decoding: encoder.encode(text), as: UTF8.self)) ?? "\"\""
    }
}

// MARK: - JSONDates

/// ISO 8601 dates, as produced by JavaScript's `JSON.stringify`: `2026-11-23T10:00:00.000Z`.
///
/// The `.iso8601` strategy of `JSONEncoder` drops the milliseconds, so a custom strategy is used.
enum JSONDates {
    private static let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let withoutFraction = Date.ISO8601FormatStyle()

    /// Formats a date with milliseconds, so no precision is lost between Swift and JavaScript.
    static func format(_ date: Date) -> String {
        date.formatted(withFraction)
    }

    /// Parses a date with or without fractional seconds.
    static func parse(_ text: String) -> Date? {
        (try? withFraction.parse(text)) ?? (try? withoutFraction.parse(text))
    }
}

// MARK: - CodingPath

enum CodingPath {
    /// A readable coding path, such as `model.items[3].id`.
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
