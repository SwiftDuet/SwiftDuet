// MARK: - ProfileKey

/// Key in `Distribute.yaml` consisting of a profile name and optional parent profiles.
///
/// `Mac` names a standalone profile; `"Mac: Base, Release"` names `Mac` inheriting from `Base` and `Release` (in
/// order). Quotes are required when inheriting because YAML forbids `: ` in unquoted scalars.
public struct ProfileKey: Equatable, Sendable {
    /// Profile name.
    public let name: String
    /// Inherited parent profile names applied left to right (later parents override earlier ones).
    public let parents: [String]

    /// Parses a profile key header (such as `Mac: Base, Release`).
    ///
    /// - Parameter key: Raw mapping key from the YAML file.
    /// - Throws: ``BundlerError`` if the name or a parent is empty, or a parent is listed more than once.
    public init(_ key: String) throws(BundlerError) {
        let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        name = parts[0].trimmingWhitespace()
        guard !name.isEmpty else {
            throw BundlerError("the profile key \"\(key)\" has no name before its colon")
        }
        guard parts.count == 2 else {
            parents = []
            return
        }
        parents = parts[1].split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingWhitespace() }
        guard !parents.contains(where: \.isEmpty) else {
            throw BundlerError("the profile key \"\(key)\" has an empty parent name")
        }
        guard Set(parents).count == parents.count else {
            throw BundlerError("the profile key \"\(key)\" names a parent twice")
        }
    }
}

// MARK: - ProfileDocument

/// Parsed `Distribute.yaml` document containing unresolved profile declarations.
public struct ProfileDocument: Sendable {
    /// Raw profile declaration before inheritance resolution.
    public struct Declaration: Sendable {
        /// Parsed profile header (name and parents).
        public let key: ProfileKey
        /// Mapping entries defined directly in this profile.
        public let body: ConfigMapping
    }

    /// Declarations in file order, the files in the order they apply; a profile declared in several files has a
    /// declaration from each.
    public let declarations: [Declaration]

    /// Profile names in file order, each once, where it's first declared.
    public var names: [String] {
        var seen = Set<String>()
        return declarations.map(\.key.name).filter { seen.insert($0).inserted }
    }

    /// Parses top-level profile declarations from `root`.
    ///
    /// - Parameter root: Top-level YAML mapping whose entries define profiles.
    /// - Throws: ``BundlerError`` if a key is malformed, duplicate profile names exist, or a profile value is not a
    /// mapping.
    public init(_ root: ConfigMapping) throws(BundlerError) {
        var declarations: [Declaration] = []
        for entry in root.entries {
            let key = try ProfileKey(entry.key)
            guard !declarations.contains(where: { $0.key.name == key.name }) else {
                throw BundlerError("the profile \(key.name) is declared twice")
            }
            let body: ConfigMapping
            switch entry.value {
            case let .mapping(mapping):
                body = mapping
            case let value where value.isNull:
                body = ConfigMapping()
            default:
                throw BundlerError("the profile \(key.name) must be a dictionary, not \(entry.value.kindName)")
            }
            declarations.append(Declaration(key: key, body: body))
        }
        self.declarations = declarations
    }

    /// Creates a document whose declarations are `declarations`, in order.
    private init(declarations: [Declaration]) {
        self.declarations = declarations
    }

    /// Returns the profiles of `documents` applied one after the other, as from several configuration files.
    ///
    /// A profile that a later document declares again keeps what the earlier ones give it: when it's resolved, each
    /// of its declarations applies in turn, its parents first and then its own keys, over everything before it. So a
    /// later file can add or change keys of a profile, or give it more parents, but not take any away.
    ///
    /// ```swift
    /// // Mac: { A: 1 } layered with Mac: { B: 2 } resolves Mac to { A: 1, B: 2 }.
    /// ```
    ///
    /// - Parameter documents: The documents, in the order they apply.
    /// - Returns: A document with the declarations of all of them.
    public static func layering(_ documents: [ProfileDocument]) -> ProfileDocument {
        ProfileDocument(declarations: documents.flatMap(\.declarations))
    }

    /// Returns the first declaration named `name`, or `nil`.
    public func declaration(named name: String) -> Declaration? {
        declarations.first { $0.key.name == name }
    }

    /// Resolves `name` by recursively resolving its parents from left to right and merging the profile's own keys on
    /// top, for each of its declarations in turn.
    ///
    /// - Parameter name: Profile name to resolve.
    /// - Returns: Merged configuration mapping.
    /// - Throws: ``BundlerError`` if `name` or an ancestor is missing, or inheritance contains a cycle.
    public func resolve(_ name: String) throws(BundlerError) -> ConfigMapping {
        try resolve(name, visiting: [])
    }

    /// Recursively resolves `name` while tracking active ancestors in `visiting` to detect inheritance cycles.
    private func resolve(_ name: String, visiting: [String]) throws(BundlerError) -> ConfigMapping {
        guard !visiting.contains(name) else {
            let cycle = (visiting.drop(while: { $0 != name }) + [name]).joined(separator: " → ")
            throw BundlerError("the profiles inherit in a cycle: \(cycle)")
        }
        let layers = declarations.filter { $0.key.name == name }
        guard !layers.isEmpty else {
            if let child = visiting.last {
                throw BundlerError("the profile \(child) inherits from \(name), which doesn't exist")
            }
            throw BundlerError("the profile \(name) doesn't exist")
        }
        var result = ConfigMapping()
        for layer in layers {
            for parent in layer.key.parents {
                result = try result.merging(resolve(parent, visiting: visiting + [name]))
            }
            result = result.merging(layer.body)
        }
        return result
    }
}

extension StringProtocol {
    /// Returns the substring trimmed of leading and trailing whitespace and newlines.
    func trimmingWhitespace() -> String {
        let isWhitespace: (Character) -> Bool = { $0.isWhitespace }
        guard let start = firstIndex(where: { !isWhitespace($0) }),
              let end = lastIndex(where: { !isWhitespace($0) }) else {
            return ""
        }
        return .init(self[start ... end])
    }
}
