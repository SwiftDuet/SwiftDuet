// MARK: - SchemaType

/// The type a key of the configuration file takes.
indirect enum SchemaType: Sendable {
    /// A scalar, read as text: `1.2` and `true` are the strings `1.2` and `true`.
    case string
    /// `true` or `false`.
    case bool
    /// An integer of zero or more.
    case integer
    /// A list of scalars, read as text.
    case stringList
    /// A list of scalars, read as text, or one of the given words.
    case stringListOr([String])
    /// One of the given words.
    case choice([String])
    /// A list of the given words.
    case choiceList([String])
    /// A dictionary with the given keys.
    case dictionary([SchemaField])
    /// A dictionary of anything, which sd-cli bundle passes on without checking its keys, such as `InfoPlist`.
    case freeform
}

// MARK: - SchemaField

/// A key that the configuration file can have in a dictionary, and its type.
struct SchemaField: Sendable {
    /// The key.
    let name: String
    /// Its type.
    let type: SchemaType

    /// Creates a field.
    init(_ name: String, _ type: SchemaType) {
        self.name = name
        self.type = type
    }
}

// MARK: - Schema

/// The keys of a profile: those common to every format, and each format's.
enum Schema {
    /// The keys of a format, `MacOSAppBundle`.
    static let macOSAppBundle: [SchemaField] = [
        SchemaField("AppIcon", .string),
        SchemaField("Icns", .string),
        SchemaField("ExecutableName", .string),
        SchemaField("Architectures", .choiceList(Architecture.allCases.map(\.rawValue))),
        SchemaField("MinimumSystemVersion", .string),
        SchemaField("Category", .string),
        SchemaField("InfoPlist", .freeform),
        SchemaField("Signature", .dictionary([
            SchemaField("Identity", .string),
            SchemaField("Entitlements", .string),
            SchemaField("HardenedRuntime", .bool),
            SchemaField("Timestamp", .bool),
        ])),
        SchemaField("Notarization", .dictionary([
            SchemaField("KeychainProfile", .string),
            SchemaField("Keychain", .string),
            SchemaField("APIKey", .string),
            SchemaField("APIKeyID", .string),
            SchemaField("APIIssuer", .string),
            SchemaField("Timeout", .string),
            SchemaField("Staple", .bool),
        ])),
        SchemaField("ZipArchive", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("Level", .integer),
        ])),
    ]

    /// The keys of a format, `WindowsExeFolder`.
    static let windowsExeFolder: [SchemaField] = [
        SchemaField("Ico", .string),
        SchemaField("ExecutableName", .string),
        SchemaField("Packaging", .choice(Packaging.allCases.map(\.rawValue))),
        SchemaField("WrappeCompressionLevel", .integer),
        SchemaField("AddVisualC++Runtime", .bool),
        SchemaField("Console", .bool),
        SchemaField("DPIAwareness", .choice(WindowsExeFolderOptions.DPIAwareness.allCases.map(\.rawValue))),
        SchemaField("CompanyName", .string),
        SchemaField("FileDescription", .string),
        SchemaField("ZipArchive", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("Level", .choice(WindowsExeFolderOptions.ZipArchive.CompressionLevel.allCases.map(\.rawValue))),
            SchemaField("RootDirectory", .string),
        ])),
    ]

    /// The keys of a format, `LinuxElfFolder`.
    static let linuxElfFolder: [SchemaField] = [
        SchemaField("ExecutableName", .string),
        SchemaField("Packaging", .choice(Packaging.allCases.map(\.rawValue))),
        SchemaField("WrappeCompressionLevel", .integer),
        SchemaField("Categories", .stringList),
        SchemaField("DesktopEntry", .freeform),
        SchemaField("TapeArchive", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("RootDirectory", .string),
            SchemaField("Compress", .dictionary([
                SchemaField(
                    "Compressor",
                    .choice(LinuxElfFolderOptions.TapeArchive.Compressor.allCases.map(\.rawValue))
                ),
                SchemaField("Level", .integer),
            ])),
        ])),
    ]

    /// The keys of a profile.
    static let profile: [SchemaField] = [
        SchemaField("AppID", .string),
        SchemaField("Name", .string),
        SchemaField("Version", .string),
        SchemaField("BuildNumber", .integer),
        SchemaField("Product", .string),
        SchemaField("Configuration", .choice(BuildConfiguration.allCases.map(\.rawValue))),
        SchemaField("Traits", .stringListOr(["all"])),
        SchemaField("DefaultTraits", .bool),
        SchemaField("SwiftBuildFlags", .stringList),
        SchemaField("Icon", .string),
        SchemaField("Copyright", .string),
        SchemaField("URLSchemes", .stringList),
        SchemaField("Licenses", .bool),
        SchemaField(FormatKey.macOSAppBundle.rawValue, .dictionary(macOSAppBundle)),
        SchemaField(FormatKey.windowsExeFolder.rawValue, .dictionary(windowsExeFolder)),
        SchemaField(FormatKey.linuxElfFolder.rawValue, .dictionary(linuxElfFolder)),
    ]

    /// Checks a dictionary against its fields: a key that isn't one of them gives a warning, and a value of the wrong
    /// type an error.
    ///
    /// - Parameters:
    ///   - mapping: The dictionary.
    ///   - fields: Its keys and their types.
    ///   - path: The dictionary's path, such as `Mac.MacOSAppBundle`, for the messages.
    ///   - warnings: Where the warnings go.
    /// - Throws: ``BundlerError`` for the first value of the wrong type.
    static func check(
        _ mapping: ConfigMapping,
        fields: [SchemaField],
        path: String,
        warnings: inout [String]
    ) throws(BundlerError) {
        for entry in mapping.entries {
            let entryPath = "\(path).\(entry.key)"
            guard let field = fields.first(where: { $0.name == entry.key }) else {
                var warning = "\(entryPath) isn't a key that sd-cli bundle knows, and is ignored"
                if let suggestion = closest(to: entry.key, among: fields.map(\.name)) {
                    warning += "; did you mean \(suggestion)?"
                }
                warnings.append(warning)
                continue
            }
            try check(entry.value, type: field.type, path: entryPath, warnings: &warnings)
        }
    }

    /// Checks a value against its type.
    private static func check(
        _ value: ConfigValue,
        type: SchemaType,
        path: String,
        warnings: inout [String]
    ) throws(BundlerError) {
        switch type {
        case .string:
            guard value.text != nil else {
                throw BundlerError("\(path) must be a string, not \(value.kindName)")
            }
        case .bool:
            guard case let .scalar(scalar) = value, scalar.kind == .bool else {
                throw BundlerError("\(path) must be true or false, not \(value.kindName)")
            }
        case .integer:
            guard case let .scalar(scalar) = value, scalar.kind == .int, let number = Int(scalar.text),
                  number >= 0 else {
                throw BundlerError("\(path) must be an integer of zero or more")
            }
        case .stringList:
            guard case let .sequence(elements) = value, elements.allSatisfy({ $0.text != nil }) else {
                throw BundlerError("\(path) must be a list of strings")
            }
        case let .stringListOr(words):
            if let text = value.text {
                guard words.contains(text) else {
                    throw BundlerError("\(path) must be a list of strings, or \(words.joined(separator: " or "))")
                }
            }
            else {
                guard case let .sequence(elements) = value, elements.allSatisfy({ $0.text != nil }) else {
                    throw BundlerError("\(path) must be a list of strings, or \(words.joined(separator: " or "))")
                }
            }
        case let .choice(choices):
            guard let text = value.text, choices.contains(text) else {
                throw BundlerError("\(path) must be one of \(choices.joined(separator: ", "))")
            }
        case let .choiceList(choices):
            guard case let .sequence(elements) = value,
                  elements.allSatisfy({ $0.text.map(choices.contains) ?? false }) else {
                throw BundlerError("\(path) must be a list of \(choices.joined(separator: ", "))")
            }
        case let .dictionary(fields):
            guard case let .mapping(mapping) = value else {
                throw BundlerError("\(path) must be a dictionary, not \(value.kindName)")
            }
            try check(mapping, fields: fields, path: path, warnings: &warnings)
        case .freeform:
            guard case .mapping = value else {
                throw BundlerError("\(path) must be a dictionary, not \(value.kindName)")
            }
        }
    }

    /// The name among `names` that's closest to `key`, ignoring case, if it's close enough to be a likely typo.
    static func closest(to key: String, among names: [String]) -> String? {
        let lowercased = Array(key.lowercased())
        let scored = names.map { name in
            (name, editDistance(lowercased, Array(name.lowercased())))
        }
        guard let best = scored.min(by: { $0.1 < $1.1 }) else {
            return nil
        }
        return best.1 <= max(2, key.count / 3) ? best.0 : nil
    }

    /// The number of characters to insert, delete or replace to turn one text into another (Levenshtein's).
    private static func editDistance(_ first: [Character], _ second: [Character]) -> Int {
        var previous = Array(0 ... second.count)
        for (i, a) in first.enumerated() {
            var current = [i + 1]
            for (j, b) in second.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (a == b ? 0 : 1)))
            }
            previous = current
        }
        return previous[second.count]
    }
}
