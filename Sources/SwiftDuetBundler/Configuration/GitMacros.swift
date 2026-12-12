import Foundation

// MARK: - GitRepository

/// What the macros of a profile read from git.
public protocol GitRepository {
    /// The latest tag reachable from the current commit, as git names it.
    func latestTag() throws(BundlerError) -> String
    /// The short hash of the current commit.
    func shortCommitHash() throws(BundlerError) -> String
}

// MARK: - GitMacros

/// The macros of git, which every string of a profile can have, wherever they appear, replaced after inheritance and
/// before the profile's values are checked.
///
/// - `#GitTag`: the latest git tag, without the `v` before its first number: `v3.5.2` gives `3.5.2`.
/// - `#GitCommit`: the short hash of the current commit, 12 characters long.
///
/// ```yaml
/// Version: "#GitTag-#GitCommit"       # 3.5.2-d5487fbb2c65
/// MacOSAppBundle:
///   ZipArchive:
///     FileName: UUIDBar-#GitTag.zip    # UUIDBar-3.5.2.zip
/// ```
///
/// The values of every key are strings, those of dictionaries such as `InfoPlist` and of lists such as `Categories`
/// included; the keys themselves aren't. git is asked about each macro once, the first time a string has it, so a
/// profile without macros never needs it.
struct GitMacros {
    /// The macro of the latest git tag.
    static let gitTag = "#GitTag"
    /// The macro of the current commit's short hash.
    static let gitCommit = "#GitCommit"

    /// The repository that the macros read.
    private let repository: any GitRepository
    /// The latest tag, without its `v`, once git has given it.
    private var tag: String?
    /// The short hash of the current commit, once git has given it.
    private var commit: String?

    /// Creates the macros of a repository, which isn't read until a string has one.
    ///
    /// - Parameter repository: The repository.
    init(repository: any GitRepository) {
        self.repository = repository
    }

    /// Whether a text has a macro.
    ///
    /// - Parameter text: The text.
    /// - Returns: `true` if it contains `#GitTag` or `#GitCommit`.
    static func used(in text: String) -> Bool {
        text.contains(gitTag) || text.contains(gitCommit)
    }

    /// A text with its macros replaced.
    ///
    /// - Parameter text: The text.
    /// - Returns: The text, with every `#GitTag` and `#GitCommit` replaced.
    /// - Throws: ``BundlerError`` if git can't give what a macro needs, such as a tag in a repository without one.
    mutating func replacing(in text: String) throws(BundlerError) -> String {
        var result = text
        if result.contains(Self.gitTag) {
            result = try result.replacingOccurrences(of: Self.gitTag, with: latestTag())
        }
        if result.contains(Self.gitCommit) {
            result = try result.replacingOccurrences(of: Self.gitCommit, with: shortCommitHash())
        }
        return result
    }

    /// A dictionary with the macros of every string in it replaced, all the way down; its keys stay as they are.
    ///
    /// - Parameter mapping: The dictionary, such as a profile's values after inheritance.
    /// - Returns: The dictionary, in the same order.
    /// - Throws: ``BundlerError`` if git can't give what a macro needs.
    mutating func replacing(in mapping: ConfigMapping) throws(BundlerError) -> ConfigMapping {
        var result = mapping
        for entry in mapping.entries {
            result[entry.key] = try replacing(in: entry.value)
        }
        return result
    }

    /// A value with the macros of every string in it replaced.
    private mutating func replacing(in value: ConfigValue) throws(BundlerError) -> ConfigValue {
        switch value {
        case let .scalar(scalar) where Self.used(in: scalar.text):
            return try .scalar(ConfigScalar(replacing(in: scalar.text), kind: scalar.kind))
        case .scalar:
            return value
        case let .sequence(elements):
            var result: [ConfigValue] = []
            for element in elements {
                try result.append(replacing(in: element))
            }
            return .sequence(result)
        case let .mapping(mapping):
            return try .mapping(replacing(in: mapping))
        }
    }

    /// The latest tag without the `v` before its first number, from git the first time.
    private mutating func latestTag() throws(BundlerError) -> String {
        if let tag {
            return tag
        }
        let name = try repository.latestTag()
        let tag = Self.withoutVersionPrefix(name)
        self.tag = tag
        return tag
    }

    /// The short hash of the current commit, from git the first time.
    private mutating func shortCommitHash() throws(BundlerError) -> String {
        if let commit {
            return commit
        }
        let commit = try repository.shortCommitHash()
        self.commit = commit
        return commit
    }

    /// A tag without the `v` or `V` that comes before its first number, as in `v3.5.2`; any other tag as it is.
    static func withoutVersionPrefix(_ tag: String) -> String {
        guard let first = tag.first, first == "v" || first == "V",
              let second = tag.dropFirst().first, ("0" ... "9").contains(second) else {
            return tag
        }
        return .init(tag.dropFirst())
    }
}

// MARK: - NoGitRepository

/// The repository of a profile read without one, such as in tests: a macro is an error.
public struct NoGitRepository: GitRepository {
    /// Creates the repository that isn't there.
    public init() {
    }

    /// Throws: there's no tag to give.
    public func latestTag() throws(BundlerError) -> String {
        throw BundlerError("#GitTag needs the package's git repository, which sd-cli bundle wasn't given")
    }

    /// Throws: there's no commit to give.
    public func shortCommitHash() throws(BundlerError) -> String {
        throw BundlerError("#GitCommit needs the package's git repository, which sd-cli bundle wasn't given")
    }
}
