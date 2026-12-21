// MARK: - PageRange + Header

extension PageRange {
    /// Parses an HTTP `Range` header such as `bytes=0-499`, `bytes=500-`, or `bytes=-500`.
    ///
    /// Returns `nil` when the header is absent, malformed, or specifies multiple ranges (requesting the entire resource
    /// per HTTP semantics). Numbers overflowing `Int` are clamped to `Int.max`.
    init?(header: String?) {
        guard let header else {
            return nil
        }
        // Printable ASCII, which headers nearly always are, has no whitespace to remove.
        let isPlain = header.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F }
        let text = isPlain ? header : header.filter { !$0.isWhitespace }
        guard text.lowercased().hasPrefix("bytes="), !text.utf8.contains(UInt8(ascii: ",")) else {
            return nil
        }
        let specifier = text.dropFirst("bytes=".count)
        guard let dash = specifier.firstIndex(of: "-") else {
            return nil
        }
        let first = specifier[..<dash]
        let last = specifier[specifier.index(after: dash)...]
        if first.isEmpty {
            guard let count = Self.number(last) else {
                return nil
            }
            self = .last(count)
        }
        else if last.isEmpty {
            guard let start = Self.number(first) else {
                return nil
            }
            self = .from(start)
        }
        else {
            guard let start = Self.number(first), let end = Self.number(last), start <= end else {
                return nil
            }
            self = .between(start ... end)
        }
    }

    /// The number that a part of the header writes in decimal digits, `Int.max` if it's larger, or `nil` if it isn't a
    /// number. Only the ASCII digits count, compared by their bytes: a `Character` with a combining mark, such as
    /// `0\u{301}`, falls within `"0" ... "9"`.
    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0) }) else {
            return nil
        }
        return Int(text) ?? .max
    }
}
