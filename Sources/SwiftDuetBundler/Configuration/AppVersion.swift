// MARK: - GitRepository

/// What the version's macros read from git.
public protocol GitRepository {
    /// The latest tag reachable from the current commit, as git names it.
    func latestTag() throws(BundlerError) -> String
    /// The short hash of the current commit.
    func shortCommitHash() throws(BundlerError) -> String
}

// MARK: - AppVersion

/// The application's version, after its macros are replaced.
///
/// `Version` in a profile can use two macros, replaced wherever they appear:
///
/// - `#GitTag`: the latest git tag, without a leading `v`. It must start with `X.Y.Z`: `v3.5.2` gives `3.5.2`, and
///   `v1.2.0-beta.1` gives `1.2.0-beta.1`.
/// - `#GitCommit`: the short hash of the current commit, 12 characters long.
///
/// ```yaml
/// Version: "#GitTag-#GitCommit"    # 3.5.2-d5487fbb2c65
/// ```
///
/// The version must start with `X.Y.Z`, which is what the fields that take only numbers get.
public struct AppVersion: Equatable, Sendable {
    /// The macro of the latest git tag.
    public static let gitTagMacro = "#GitTag"
    /// The macro of the current commit's short hash.
    public static let gitCommitMacro = "#GitCommit"

    /// The whole version, such as `3.5.2-d5487fbb2c65`.
    public let text: String
    /// Its numeric start, `X.Y.Z`, such as `3.5.2`.
    public let numeric: String

    /// Whether a declared version uses a macro, and so needs git.
    ///
    /// - Parameter declared: The version, as the profile gives it.
    /// - Returns: `true` if it contains `#GitTag` or `#GitCommit`.
    public static func usesMacros(_ declared: String) -> Bool {
        declared.contains(gitTagMacro) || declared.contains(gitCommitMacro)
    }

    /// Replaces the macros of a declared version and checks it.
    ///
    /// - Parameters:
    ///   - declared: The version, as the profile gives it.
    ///   - git: The repository the macros read.
    /// - Throws: ``BundlerError`` if git fails, the tag doesn't start with `X.Y.Z`, or neither does the version.
    public init(_ declared: String, git: some GitRepository) throws(BundlerError) {
        var text = declared
        if text.contains(Self.gitTagMacro) {
            let tag = try git.latestTag()
            let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
            guard Self.numericPrefix(of: version) != nil else {
                throw BundlerError("the latest git tag, \(tag), doesn't start with X.Y.Z or vX.Y.Z")
            }
            text = text.replacingOccurrences(of: Self.gitTagMacro, with: version)
        }
        if text.contains(Self.gitCommitMacro) {
            text = try text.replacingOccurrences(of: Self.gitCommitMacro, with: git.shortCommitHash())
        }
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
