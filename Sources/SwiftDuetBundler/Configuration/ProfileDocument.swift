// MARK: - ProfileKey

/// A profile's key in the configuration file: its name, and the profiles it inherits from.
///
/// `Mac` names a profile without parents; `"Mac: Base, Release"` names `Mac`, which inherits from `Base` and then from
/// `Release`. The key needs quotes when it names parents, because YAML doesn't allow `: ` in a plain key.
public struct ProfileKey: Equatable, Sendable {
    /// The profile's name.
    public let name: String
    /// The profiles it inherits from, in the order they apply: each one's values replace the previous ones'.
    public let parents: [String]

    /// Reads a key of the configuration file.
    ///
    /// - Parameter key: The key, such as `Mac: Base, Release`.
    /// - Throws: ``BundlerError`` if the name or a parent is empty, or a parent is named twice.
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

/// The profiles of a configuration file, before any is resolved.
public struct ProfileDocument: Sendable {
    /// A profile as the file declares it.
    public struct Declaration: Sendable {
        /// The key: the name and the parents.
        public let key: ProfileKey
        /// The values the profile itself gives, before inheritance.
        public let body: ConfigMapping
    }

    /// The profiles, in the file's order.
    public let declarations: [Declaration]

    /// The names of the profiles, in the file's order.
    public var names: [String] {
        declarations.map(\.key.name)
    }

    /// Reads the profiles of a configuration file's top-level dictionary.
    ///
    /// - Parameter root: The top-level dictionary, whose keys are profile keys and whose values are dictionaries.
    /// - Throws: ``BundlerError`` if a key is malformed, two keys name the same profile, or a profile isn't a
    /// dictionary.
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

    /// The declaration of a profile, or `nil`.
    public func declaration(named name: String) -> Declaration? {
        declarations.first { $0.key.name == name }
    }

    /// A profile's values after inheritance: its parents', resolved in the same way, merged from left to right, and its
    /// own over them.
    ///
    /// - Parameter name: The profile's name.
    /// - Returns: The merged dictionary.
    /// - Throws: ``BundlerError`` if the profile or a parent doesn't exist, or the inheritance makes a cycle.
    public func resolve(_ name: String) throws(BundlerError) -> ConfigMapping {
        try resolve(name, visiting: [])
    }

    /// Resolves a profile, whose descendants being resolved are `visiting`, to find cycles.
    private func resolve(_ name: String, visiting: [String]) throws(BundlerError) -> ConfigMapping {
        guard !visiting.contains(name) else {
            let cycle = (visiting.drop(while: { $0 != name }) + [name]).joined(separator: " → ")
            throw BundlerError("the profiles inherit in a cycle: \(cycle)")
        }
        guard let declaration = declaration(named: name) else {
            if let child = visiting.last {
                throw BundlerError("the profile \(child) inherits from \(name), which doesn't exist")
            }
            throw BundlerError("the profile \(name) doesn't exist")
        }
        var result = ConfigMapping()
        for parent in declaration.key.parents {
            result = try result.merging(resolve(parent, visiting: visiting + [name]))
        }
        return result.merging(declaration.body)
    }
}

extension StringProtocol {
    /// The text without spaces, tabs and line breaks at either end.
    func trimmingWhitespace() -> String {
        let isWhitespace: (Character) -> Bool = { $0.isWhitespace }
        guard let start = firstIndex(where: { !isWhitespace($0) }),
              let end = lastIndex(where: { !isWhitespace($0) }) else {
            return ""
        }
        return .init(self[start ... end])
    }
}
