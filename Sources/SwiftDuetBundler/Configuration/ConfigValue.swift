import Yams

// MARK: - ConfigValue

/// Intermediate representation of a parsed YAML configuration value prior to schema validation.
///
/// Decoded from YAML once so profile inheritance and schema checking are decoupled from `Yams`.
public indirect enum ConfigValue: Equatable, Sendable {
    /// Scalar value (string, number, Boolean, or null).
    case scalar(ConfigScalar)
    /// Sequence of values.
    case sequence([ConfigValue])
    /// Ordered key-value mapping preserving declaration order.
    case mapping(ConfigMapping)

    /// Scalar text value, or `nil` if non-scalar or null.
    var text: String? {
        guard case let .scalar(scalar) = self, scalar.kind != .null else {
            return nil
        }
        return scalar.text
    }

    /// Whether this value is an explicit or implicit null scalar.
    var isNull: Bool {
        switch self {
        case let .scalar(scalar):
            scalar.kind == .null
        default:
            false
        }
    }

    /// Human-readable kind name used in type-mismatch error messages.
    var kindName: String {
        switch self {
        case let .scalar(scalar):
            switch scalar.kind {
            case .string: "a string"
            case .bool: "a Boolean"
            case .int: "an integer"
            case .float: "a number"
            case .null: "nothing"
            }
        case .sequence:
            "a list"
        case .mapping:
            "a dictionary"
        }
    }
}

// MARK: - ConfigScalar

/// Parsed YAML scalar value paired with its core-schema kind.
public struct ConfigScalar: Equatable, Sendable {
    /// YAML core schema scalar type (quoted scalars are always strings).
    public enum Kind: Equatable, Sendable {
        /// String value.
        case string
        /// `true` or `false`.
        case bool
        /// Integer value.
        case int
        /// Floating-point number.
        case float
        /// Null (`null`, `~`, or empty).
        case null
    }

    /// Unquoted scalar text.
    public var text: String
    /// YAML core schema type.
    public var kind: Kind

    /// Creates a scalar value.
    ///
    /// - Parameters:
    ///   - text: Unquoted text.
    ///   - kind: YAML scalar kind.
    public init(_ text: String, kind: Kind = .string) {
        self.text = text
        self.kind = kind
    }
}

// MARK: - ConfigMapping

/// Ordered dictionary parsed from a YAML mapping preserving key order.
public struct ConfigMapping: Equatable, Sendable {
    /// Single key-value entry.
    public struct Entry: Equatable, Sendable {
        /// Entry key.
        public var key: String
        /// Entry value.
        public var value: ConfigValue
    }

    /// Entries in file order.
    public private(set) var entries: [Entry] = []

    /// Keys in file order.
    public var keys: [String] {
        entries.map(\.key)
    }

    /// Whether the mapping contains no keys.
    public var isEmpty: Bool {
        entries.isEmpty
    }

    /// Creates an empty mapping.
    public init() {
    }

    /// Creates a mapping from key-value pairs in order (duplicate keys keep the first position and last value).
    ///
    /// - Parameter entries: Key-value pairs.
    public init(_ entries: KeyValuePairs<String, ConfigValue>) {
        for (key, value) in entries {
            self[key] = value
        }
    }

    /// Accesses or updates the value for `key`. Assigning a new key appends at the end; assigning `nil` removes it.
    public subscript(key: String) -> ConfigValue? {
        get {
            entries.first { $0.key == key }?.value
        }
        set {
            let index = entries.firstIndex { $0.key == key }
            switch (index, newValue) {
            case let (index?, value?):
                entries[index].value = value
            case let (index?, nil):
                entries.remove(at: index)
            case let (nil, value?):
                entries.append(Entry(key: key, value: value))
            case (nil, nil):
                break
            }
        }
    }

    /// Returns a mapping merging `other` on top of `self`. Nested mappings under matching keys are merged recursively;
    /// all other values overwrite while retaining key order.
    ///
    /// ```swift
    /// // [A: 1, B: [C: 2, D: 3]] merging [B: [D: 4], E: 5] is [A: 1, B: [C: 2, D: 4], E: 5].
    /// ```
    ///
    /// - Parameter other: Mapping whose values take precedence.
    /// - Returns: Merged mapping.
    public func merging(_ other: ConfigMapping) -> ConfigMapping {
        var result = self
        for entry in other.entries {
            if case let .mapping(base)? = result[entry.key], case let .mapping(over) = entry.value {
                result[entry.key] = .mapping(base.merging(over))
            }
            else {
                result[entry.key] = entry.value
            }
        }
        return result
    }
}

// MARK: - Reading YAML

public extension ConfigMapping {
    /// Parses a YAML configuration document, requiring the root node to be a mapping (empty documents return an empty
    /// mapping).
    ///
    /// - Parameters:
    ///   - yaml: Raw YAML text.
    ///   - file: File name used in diagnostic messages.
    /// - Returns: Top-level mapping.
    /// - Throws: ``BundlerError`` if the document is invalid YAML, non-mapping at root, uses non-scalar keys, or
    /// contains duplicate keys.
    static func parsing(yaml: String, file: String) throws(BundlerError) -> ConfigMapping {
        let node: Node?
        do {
            node = try Yams.compose(yaml: yaml)
        }
        catch {
            var message = "\(file) isn't valid YAML: \(error)"
            if "\(error)".contains("mapping values are not allowed") {
                message += "\nPut a profile key that names parents in quotes, as in \"Mac: Base\":"
            }
            throw BundlerError(message)
        }
        guard let node else {
            return .init()
        }
        guard case let .mapping(mapping) = try ConfigValue(node, path: file) else {
            throw BundlerError("\(file) must be a dictionary of profiles")
        }
        return mapping
    }
}

extension ConfigValue {
    /// Converts a Yams `Node` into a ``ConfigValue`` with `path` for error context.
    init(_ node: Node, path: String) throws(BundlerError) {
        switch node {
        case let .scalar(scalar):
            self = .scalar(ConfigScalar(scalar.string, kind: Self.kind(of: scalar)))
        case let .sequence(sequence):
            var values: [ConfigValue] = []
            for (index, element) in sequence.enumerated() {
                try values.append(ConfigValue(element, path: "\(path)[\(index)]"))
            }
            self = .sequence(values)
        case let .mapping(mapping):
            var result = ConfigMapping()
            for (keyNode, valueNode) in mapping {
                guard case let .scalar(keyScalar) = keyNode else {
                    throw BundlerError("\(path) has a key that isn't a string")
                }
                let key = keyScalar.string
                guard result[key] == nil else {
                    throw BundlerError("\(path) has the key \(key) twice")
                }
                result[key] = try ConfigValue(valueNode, path: "\(path).\(key)")
            }
            self = .mapping(result)
        default:
            throw BundlerError("\(path) uses an alias, which sd-cli bundle doesn't read: use inheritance instead")
        }
    }

    /// Determines the YAML core schema scalar kind for `scalar` (quoted scalars are always strings).
    private static func kind(of scalar: Node.Scalar) -> ConfigScalar.Kind {
        guard scalar.style == .plain || scalar.style == .any else {
            return .string
        }
        switch Node.scalar(scalar).tag.description {
        case Tag.Name.bool.rawValue: return .bool
        case Tag.Name.int.rawValue: return .int
        case Tag.Name.float.rawValue: return .float
        case Tag.Name.null.rawValue: return .null
        default: return .string
        }
    }
}
