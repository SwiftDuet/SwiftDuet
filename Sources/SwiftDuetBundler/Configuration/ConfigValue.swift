import Yams

// MARK: - ConfigValue

/// A value of the configuration file as YAML wrote it, before the schema gives it a meaning.
///
/// The file is read into these values once, so that inheritance and validation don't depend on Yams.
public indirect enum ConfigValue: Equatable, Sendable {
    /// A scalar: a string, a number, a Boolean or null.
    case scalar(ConfigScalar)
    /// A list.
    case sequence([ConfigValue])
    /// A dictionary, in the order the file wrote it.
    case mapping(ConfigMapping)

    /// The scalar's text, or `nil` if the value isn't a scalar or is null.
    var text: String? {
        guard case let .scalar(scalar) = self, scalar.kind != .null else {
            return nil
        }
        return scalar.text
    }

    /// Whether the value is a null scalar, as a key with nothing after it is.
    var isNull: Bool {
        switch self {
        case let .scalar(scalar):
            scalar.kind == .null
        default:
            false
        }
    }

    /// A word for the value's kind, for the messages of type errors.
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

/// A scalar of the configuration file: its text, and the type that YAML's rules give it.
public struct ConfigScalar: Equatable, Sendable {
    /// The type YAML's core schema gives a scalar. A quoted scalar is always a string.
    public enum Kind: Equatable, Sendable {
        /// Text.
        case string
        /// `true` or `false`.
        case bool
        /// An integer.
        case int
        /// A number with a fraction or an exponent.
        case float
        /// Nothing: `null`, `~`, or no value at all.
        case null
    }

    /// The text, as the file wrote it, without quotes.
    public var text: String
    /// The type YAML gives the text.
    public var kind: Kind

    /// Creates a scalar.
    ///
    /// - Parameters:
    ///   - text: The text, without quotes.
    ///   - kind: The type YAML gives it.
    public init(_ text: String, kind: Kind = .string) {
        self.text = text
        self.kind = kind
    }
}

// MARK: - ConfigMapping

/// A dictionary of the configuration file, whose keys keep the order the file gave them.
public struct ConfigMapping: Equatable, Sendable {
    /// A key and its value.
    public struct Entry: Equatable, Sendable {
        /// The key.
        public var key: String
        /// The value.
        public var value: ConfigValue
    }

    /// The entries, in the file's order.
    public private(set) var entries: [Entry] = []

    /// The keys, in the file's order.
    public var keys: [String] {
        entries.map(\.key)
    }

    /// Whether the dictionary has no keys.
    public var isEmpty: Bool {
        entries.isEmpty
    }

    /// Creates an empty dictionary.
    public init() {
    }

    /// Creates a dictionary from keys and values, in order; a repeated key keeps its first place and its last value.
    ///
    /// - Parameter entries: The keys and their values.
    public init(_ entries: KeyValuePairs<String, ConfigValue>) {
        for (key, value) in entries {
            self[key] = value
        }
    }

    /// The value of a key, or `nil`. Setting a key that isn't there adds it at the end; setting `nil` removes it.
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

    /// This dictionary with `other`'s keys over it: dictionaries under the same key merge in the same way, and any
    /// other value of `other` replaces this one's, keeping its place.
    ///
    /// ```swift
    /// // [A: 1, B: [C: 2, D: 3]] merging [B: [D: 4], E: 5] is [A: 1, B: [C: 2, D: 4], E: 5].
    /// ```
    ///
    /// - Parameter other: The dictionary whose values win.
    /// - Returns: The merged dictionary.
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
    /// Reads the text of a configuration file, whose top level must be a dictionary.
    ///
    /// - Parameters:
    ///   - yaml: The text of the file.
    ///   - file: The file's name, for the messages.
    /// - Returns: The top-level dictionary; an empty file gives an empty one.
    /// - Throws: ``BundlerError`` if the text isn't YAML, its top level isn't a dictionary, a key isn't a scalar, or a
    /// dictionary repeats a key.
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
    /// Converts a node of Yams, whose path names it in the messages.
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

    /// The type YAML's rules give a scalar; quoted scalars are strings.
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
