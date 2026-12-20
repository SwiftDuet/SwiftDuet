// MARK: - AppVersion

/// Application version parsed from the profile's `Version` field after ``ProfileMacros`` expansion.
///
/// Must begin with a `X.Y.Z` numeric triplet (used for numeric OS fields), followed by any optional suffix:
///
/// ```swift
/// let version = try AppVersion("3.5.2-d5487fbb2c65")
/// version.numeric    // 3.5.2
/// ```
public struct AppVersion: Equatable, Sendable {
    /// Full version string, such as `3.5.2-d5487fbb2c65`.
    public let text: String
    /// Leading numeric `X.Y.Z` triplet, such as `3.5.2`.
    public let numeric: String

    /// Parses and validates an application version string.
    ///
    /// - Parameter text: Macro-expanded version string.
    /// - Throws: ``BundlerError`` if `text` does not begin with `X.Y.Z`.
    public init(_ text: String) throws(BundlerError) {
        guard let numeric = Self.numericPrefix(of: text) else {
            throw BundlerError("the version, \(text), doesn't start with X.Y.Z, three numbers separated by full stops")
        }
        self.text = text
        self.numeric = numeric
    }

    /// Extracts the leading `X.Y.Z` triplet (three ASCII integer components separated by dots), or returns `nil`.
    static func numericPrefix(of version: String) -> String? {
        var rest = Substring(version)
        var numbers: [Substring] = []
        while numbers.count < 3 {
            if !numbers.isEmpty {
                guard rest.first == "." else {
                    return nil
                }
                rest = rest.dropFirst()
            }
            let digits = rest.prefix { ("0" ... "9").contains($0) }
            guard !digits.isEmpty else {
                return nil
            }
            numbers.append(digits)
            rest = rest.dropFirst(digits.count)
        }
        return numbers.joined(separator: ".")
    }
}
