// MARK: - AppVersion

/// The application's version: the profile's `Version`, whose macros of git are already replaced (``GitMacros``).
///
/// The version must start with `X.Y.Z`, which is what the fields that take only numbers get; anything can follow:
///
/// ```swift
/// let version = try AppVersion("3.5.2-d5487fbb2c65")
/// version.numeric    // 3.5.2
/// ```
public struct AppVersion: Equatable, Sendable {
    /// The whole version, such as `3.5.2-d5487fbb2c65`.
    public let text: String
    /// Its numeric start, `X.Y.Z`, such as `3.5.2`.
    public let numeric: String

    /// Checks a version.
    ///
    /// - Parameter text: The version, with its macros replaced.
    /// - Throws: ``BundlerError`` if it doesn't start with `X.Y.Z`.
    public init(_ text: String) throws(BundlerError) {
        guard let numeric = Self.numericPrefix(of: text) else {
            throw BundlerError("the version, \(text), doesn't start with X.Y.Z, three numbers separated by full stops")
        }
        self.text = text
        self.numeric = numeric
    }

    /// The `X.Y.Z` that a version starts with, three numbers of ASCII digits separated by full stops, or `nil`.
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
