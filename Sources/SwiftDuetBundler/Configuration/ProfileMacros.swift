import Foundation

// MARK: - GitRepository

/// Git metadata provider used when expanding profile macros.
public protocol GitRepository {
    /// Latest git tag reachable from `HEAD`.
    func latestTag() throws(BundlerError) -> String
    /// Short commit hash of `HEAD`.
    func shortCommitHash() throws(BundlerError) -> String
}

// MARK: - ProfileMacros

/// Expands macros inside profile string values after inheritance resolution and before validation:
///
/// - `#GitTag`: latest git tag with any leading numeric `v`/`V` stripped (`v3.5.2` → `3.5.2`).
/// - `#GitCommit`: 12-character short hash of the current commit.
/// - `($VAR)`: value of the environment variable `VAR`, which must be set.
///
/// ```yaml
/// Version: "#GitTag-#GitCommit"       # 3.5.2-d5487fbb2c65
/// MacOSAppBundle:
///   ZipArchive:
///     FileName: UUIDBar-($CHANNEL).zip # UUIDBar-beta.zip
/// ```
///
/// Expands recursively across scalar string values, sequences, and nested mappings (such as `InfoPlist`), leaving keys
/// unchanged. What replaces a macro isn't searched for macros again. Git is queried lazily once per macro so profiles
/// without git macros require no git repository.
struct ProfileMacros {
    /// Macro placeholder for the latest git tag.
    static let gitTag = "#GitTag"
    /// Macro placeholder for the current commit's short hash.
    static let gitCommit = "#GitCommit"

    /// Git metadata source.
    private let repository: any GitRepository
    /// Environment variables that `($VAR)` reads.
    private let environment: [String: String]
    /// Cached tag value (stripped of leading `v`) after the first lookup.
    private var tag: String?
    /// Cached commit short hash after the first lookup.
    private var commit: String?

    /// Creates a macro expander backed by `repository` (queried lazily on first macro use) and `environment`.
    ///
    /// - Parameters:
    ///   - repository: Git metadata provider.
    ///   - environment: Environment variables.
    init(repository: any GitRepository, environment: [String: String]) {
        self.repository = repository
        self.environment = environment
    }

    /// Expands all macros in `text`, in one pass.
    ///
    /// - Parameter text: Input string.
    /// - Returns: String with `#GitTag`, `#GitCommit` and every `($VAR)` replaced.
    /// - Throws: ``BundlerError`` if git cannot supply the requested metadata (such as missing tags), or an environment
    ///   variable isn't set.
    mutating func replacing(in text: String) throws(BundlerError) -> String {
        var result = ""
        var rest = text[...]
        while let start = rest.firstIndex(where: { $0 == "#" || $0 == "(" }) {
            result += rest[..<start]
            rest = rest[start...]
            if rest.hasPrefix(Self.gitTag) {
                result += try latestTag()
                rest = rest.dropFirst(Self.gitTag.count)
            }
            else if rest.hasPrefix(Self.gitCommit) {
                result += try shortCommitHash()
                rest = rest.dropFirst(Self.gitCommit.count)
            }
            else if let name = Self.variableName(atStartOf: rest) {
                guard let value = Toolbox.environmentVariable(name, in: environment) else {
                    throw BundlerError("($\(name)) needs the environment variable \(name), which isn't set")
                }
                result += value
                rest = rest.dropFirst("($)".count + name.count)
            }
            else {
                result.append(rest.removeFirst())
            }
        }
        return result + rest
    }

    /// The name in the `($VAR)` that `text` starts with, made of ASCII letters, digits and `_`, without a digit first,
    /// or `nil` if it doesn't start with one.
    private static func variableName(atStartOf text: Substring) -> String? {
        guard text.hasPrefix("($") else {
            return nil
        }
        let afterPrefix = text.dropFirst(2)
        let name = afterPrefix.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        guard let first = name.first, !first.isNumber, afterPrefix.dropFirst(name.count).first == ")" else {
            return nil
        }
        return .init(name)
    }

    /// Recursively expands macros in all string values inside `mapping`, keeping keys and order intact.
    ///
    /// - Parameter mapping: Profile configuration mapping (typically after inheritance resolution).
    /// - Returns: Expanded mapping preserving entry order.
    /// - Throws: ``BundlerError`` if git metadata lookup fails, or an environment variable isn't set.
    mutating func replacing(in mapping: ConfigMapping) throws(BundlerError) -> ConfigMapping {
        var result = mapping
        for entry in mapping.entries {
            result[entry.key] = try replacing(in: entry.value)
        }
        return result
    }

    /// Recursively expands macros within a ``ConfigValue``.
    private mutating func replacing(in value: ConfigValue) throws(BundlerError) -> ConfigValue {
        switch value {
        case let .scalar(scalar):
            return try .scalar(ConfigScalar(replacing(in: scalar.text), kind: scalar.kind))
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

    /// Lazily fetches and caches the latest git tag with any leading `v`/`V` version prefix removed.
    private mutating func latestTag() throws(BundlerError) -> String {
        if let tag {
            return tag
        }
        let name = try repository.latestTag()
        let tag = Self.withoutVersionPrefix(name)
        self.tag = tag
        return tag
    }

    /// Lazily fetches and caches the current commit's short hash.
    private mutating func shortCommitHash() throws(BundlerError) -> String {
        if let commit {
            return commit
        }
        let commit = try repository.shortCommitHash()
        self.commit = commit
        return commit
    }

    /// Strips a leading `v` or `V` when followed by a digit (e.g. `v3.5.2` → `3.5.2`); leaves other tags unchanged.
    static func withoutVersionPrefix(_ tag: String) -> String {
        guard let first = tag.first, first == "v" || first == "V",
              let second = tag.dropFirst().first, ("0" ... "9").contains(second) else {
            return tag
        }
        return .init(tag.dropFirst())
    }
}

// MARK: - NoGitRepository

/// Placeholder ``GitRepository`` used when no git repository is supplied (such as in tests); any macro expansion fails.
public struct NoGitRepository: GitRepository {
    /// Creates a missing-repository sentinel.
    public init() {
    }

    /// Always throws because no git repository is configured.
    public func latestTag() throws(BundlerError) -> String {
        throw BundlerError("#GitTag needs the package's git repository, which sd-cli bundle wasn't given")
    }

    /// Always throws because no git repository is configured.
    public func shortCommitHash() throws(BundlerError) -> String {
        throw BundlerError("#GitCommit needs the package's git repository, which sd-cli bundle wasn't given")
    }
}
