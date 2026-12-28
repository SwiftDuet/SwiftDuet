import Foundation

// MARK: - LargeInteger

/// An integer in a JSON text that a JavaScript `number` may not hold exactly.
///
/// JavaScript reads every JSON number as a double-precision value, which tells all integers apart only up to
/// ±(2^53 − 1), its `Number.MAX_SAFE_INTEGER`. A larger one becomes the nearest value without an error:
/// 9007199254740993 becomes 9007199254740992, which may be a different, valid identifier.
struct LargeInteger: Error, CustomStringConvertible {
    /// The integer as the JSON text writes it, such as `-9007199254740993`.
    let text: String
    /// Where the integer is in the JSON text.
    let range: Range<Data.Index>

    /// What's wrong with the integer, and what to use instead, for error messages.
    var description: String {
        "\(text) is too large for JavaScript, whose numbers hold every integer only up to ±9007199254740991; "
            + "use a String instead"
    }
}

// MARK: - Search

extension LargeInteger {
    /// The digits of 2^53 − 1.
    private static let largestExact = Array("9007199254740991".utf8)

    /// Returns the integers beyond ±(2^53 − 1) in the JSON text `json`, in order, leaving out what's in strings, such
    /// as the keys of a `[Int: String]`.
    ///
    /// The text doesn't say which Swift type a number comes from. Among what `JSONEncoder` writes, they include a whole
    /// `Decimal`, which JavaScript may change as well, but not a `Double`: one that large has an exponent, except for
    /// 2^53 itself.
    static func all(in json: Data) -> [LargeInteger] {
        json.withUnsafeBytes { bytes in
            var integers: [LargeInteger] = []
            var index = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte == ASCII.quotationMark {
                    index = endOfString(at: index, in: bytes)
                }
                else if byte >= ASCII.zero, byte <= ASCII.nine {
                    let end = endOfNumber(at: index, in: bytes)
                    if isLargeInteger(bytes[index ..< end]) {
                        let start = index > 0 && bytes[index - 1] == ASCII.minus ? index - 1 : index
                        integers.append(LargeInteger(
                            text: String(decoding: bytes[start ..< end], as: UTF8.self),
                            range: json.startIndex + start ..< json.startIndex + end
                        ))
                    }
                    index = end
                }
                else {
                    index += 1
                }
            }
            return integers
        }
    }

    /// Returns where the string whose opening quotation mark is at `start` ends, after its closing one.
    ///
    /// `memchr` goes through the string, which may be megabytes of Base64, much faster than a loop in a debug build.
    private static func endOfString(at start: Int, in bytes: UnsafeRawBufferPointer) -> Int {
        guard let base = bytes.baseAddress else {
            return bytes.count
        }
        var index = start + 1
        while index < bytes.count,
              let found = memchr(base + index, Int32(ASCII.quotationMark), bytes.count - index) {
            let mark = base.distance(to: UnsafeRawPointer(found))
            var backslashes = 0
            while bytes[mark - 1 - backslashes] == ASCII.backslash {
                backslashes += 1
            }
            index = mark + 1
            // After an odd number of backslashes, the quotation mark is part of the string.
            if backslashes.isMultiple(of: 2) {
                return index
            }
        }
        return bytes.count
    }

    /// Returns where the number whose first digit is at `start` ends, with its fraction and its exponent.
    private static func endOfNumber(at start: Int, in bytes: UnsafeRawBufferPointer) -> Int {
        var index = start
        while index < bytes.count {
            switch bytes[index] {
            case ASCII.comma, ASCII.closingBracket, ASCII.closingBrace, ASCII.space, ASCII.tab, ASCII.lineFeed,
                 ASCII.carriageReturn:
                return index
            default:
                index += 1
            }
        }
        return index
    }

    /// Returns whether `number`, without its sign, is an integer of more than 2^53 − 1.
    ///
    /// JSON writes numbers without leading zeros, so the longer of two integers is the larger.
    private static func isLargeInteger(_ number: Slice<UnsafeRawBufferPointer>) -> Bool {
        number.count >= largestExact.count
            && number.allSatisfy { $0 >= ASCII.zero && $0 <= ASCII.nine }
            && (number.count > largestExact.count || largestExact.lexicographicallyPrecedes(number))
    }

    /// The characters that the search looks for in a JSON text, in UTF-8.
    private enum ASCII {
        static let tab: UInt8 = 0x09
        static let lineFeed: UInt8 = 0x0A
        static let carriageReturn: UInt8 = 0x0D
        static let space: UInt8 = 0x20
        static let quotationMark: UInt8 = 0x22
        static let comma: UInt8 = 0x2C
        static let minus: UInt8 = 0x2D
        static let zero: UInt8 = 0x30
        static let nine: UInt8 = 0x39
        static let backslash: UInt8 = 0x5C
        static let closingBracket: UInt8 = 0x5D
        static let closingBrace: UInt8 = 0x7D
    }
}
