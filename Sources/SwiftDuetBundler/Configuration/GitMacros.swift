import Foundation

// MARK: - GitRepository

/// Git metadata provider used when expanding profile macros.
public protocol GitRepository {
    /// Latest git tag reachable from `HEAD`.
    func latestTag() throws(BundlerError) -> String
    /// Short commit hash of `HEAD`.
    func shortCommitHash() throws(BundlerError) -> String
}

// MARK: - GitMacros

/// Expands git macros inside profile string values after inheritance resolution and before validation:
///
/// - `#GitTag`: latest git tag with any leading numeric `v`/`V` stripped (`v3.5.2` → `3.5.2`).
/// - `#GitCommit`: 12-character short hash of the current commit.
///
/// ```yaml
/// Version: "#GitTag-#GitCommit"       # 3.5.2-d5487fbb2c65
/// MacOSAppBundle:
///   ZipArchive:
///     FileName: UUIDBar-#GitTag.zip    # UUIDBar-3.5.2.zip
/// ```
///
/// Expands recursively across scalar string values, sequences, and nested mappings (such as `InfoPlist`), leaving keys
/// unchanged. Git is queried lazily once per macro so profiles without macros require no git repository.
struct GitMacros {
    /// Macro placeholder for the latest git tag.
    static let gitTag = "#GitTag"
    /// Macro placeholder for the current commit's short hash.
    static let gitCommit = "#GitCommit"

    /// Git metadata source.
    private let repository: any GitRepository
    /// Cached tag value (stripped of leading `v`) after the first lookup.
    private var tag: String?
    /// Cached commit short hash after the first lookup.
    private var commit: String?

    /// Creates a macro expander backed by `repository` (queried lazily on first macro use).
    ///
    /// - Parameter repository: Git metadata provider.
    init(repository: any GitRepository) {
        self.repository = repository
    }

    /// Returns whether `text` contains any git macro (`#GitTag` or `#GitCommit`).
    static func used(in text: String) -> Bool {
        text.contains(gitTag) || text.contains(gitCommit)
    }

    /// Expands all git macros in `text`.
    ///
    /// - Parameter text: Input string.
    /// - Returns: String with `#GitTag` and `#GitCommit` replaced.
    /// - Throws: ``BundlerError`` if git cannot supply the requested metadata (such as missing tags).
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

    /// Recursively expands git macros in all string values inside `mapping`, keeping keys and order intact.
    ///
    /// - Parameter mapping: Profile configuration mapping (typically after inheritance resolution).
    /// - Returns: Expanded mapping preserving entry order.
    /// - Throws: ``BundlerError`` if git metadata lookup fails.
    mutating func replacing(in mapping: ConfigMapping) throws(BundlerError) -> ConfigMapping {
        var result = mapping
        for entry in mapping.entries {
            result[entry.key] = try replacing(in: entry.value)
        }
        return result
    }

    /// Recursively expands git macros within a ``ConfigValue``.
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
