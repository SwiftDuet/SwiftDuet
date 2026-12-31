// MARK: - SchemaType

/// Expected value schema for a configuration key.
public indirect enum SchemaType: Sendable {
    /// Scalar converted to text (`1.2` and `true` become `"1.2"` and `"true"`).
    case string
    /// Boolean (`true` or `false`).
    case bool
    /// Non-negative integer.
    case integer
    /// List of scalars converted to text.
    case stringList
    /// List of scalars, or one of the specified literal keywords.
    case stringListOr([String])
    /// Single keyword from the allowed choices.
    case choice([String])
    /// List of keywords from the allowed choices.
    case choiceList([String])
    /// Nested mapping with fixed schema fields.
    case dictionary([SchemaField])
    /// Boolean, or nested mapping with fixed schema fields.
    case boolOrDictionary([SchemaField])
    /// String (such as a file's path), or nested mapping with fixed schema fields.
    case stringOrDictionary([SchemaField])
    /// List of nested mappings, each with the same fixed schema fields.
    case dictionaryList([SchemaField])
    /// Arbitrary mapping passed through without key validation (such as `InfoPlist`).
    case freeform
}

// MARK: - SchemaField

/// Allowed configuration mapping key paired with its expected ``SchemaType``.
public struct SchemaField: Sendable {
    /// Field key name.
    public let name: String
    /// Expected field type.
    public let type: SchemaType
    /// Path, in the same mapping, of the key that replaces this one (such as `FreeDesktopIcon.SVGIcon`), or `nil` if
    /// the field isn't deprecated. A deprecated key still works, with a warning.
    public let replacement: String?

    /// Creates a schema field descriptor, deprecated if it has a `replacement`.
    init(_ name: String, _ type: SchemaType, replacedBy replacement: String? = nil) {
        self.name = name
        self.type = type
        self.replacement = replacement
    }

    /// The warning for this deprecated key in `mapping`, or `nil` if it isn't deprecated.
    ///
    /// - Parameters:
    ///   - mapping: Mapping that has the key: when it has the replacement too, the deprecated key is ignored.
    ///   - path: Dot-separated path of `mapping` for diagnostics (such as `Linux.LinuxElfFolder`).
    func deprecationWarning(in mapping: ConfigMapping, path: String) -> String? {
        guard let replacement else {
            return nil
        }
        let key = String(replacement.prefix { $0 != "." })
        return mapping[key] == nil
            ? "\(path).\(name) is deprecated: use \(path).\(replacement) instead"
            : "\(path).\(name) is deprecated, and is ignored because \(path).\(key) replaces it"
    }
}

// MARK: - Schema

/// Expected schema definitions for `Distribute.yaml` profiles and format blocks: every key that `sd-cli bundle` knows,
/// with the type of its value.
///
/// ```swift
/// for field in Schema.profile {
///     print(field.name)    // AppID, Name, Version, …
/// }
/// ```
public enum Schema {
    /// Schema fields for `MacOSAppBundle`.
    static let macOSAppBundle: [SchemaField] = [
        SchemaField("AppIcon", .string),
        SchemaField("Icns", .string),
        SchemaField("ExecutableName", .string),
        SchemaField("Architectures", .choiceList(Architecture.allCases.map(\.rawValue))),
        SchemaField("MinimumSystemVersion", .string),
        SchemaField("Category", .string),
        SchemaField("ApplicationIsAgent", .bool),
        SchemaField("ApplicationProhibitsMultipleInstances", .bool),
        SchemaField("DefaultLocalization", .string),
        SchemaField("Localizations", .stringList),
        SchemaField("SupportsAutomaticTermination", .bool),
        SchemaField("SupportsSuddenTermination", .bool),
        SchemaField("AppTransportSecuritySettings", .dictionary([
            SchemaField("AllowArbitraryLoads", .bool),
            SchemaField("AllowArbitraryLoadsInWebContent", .bool),
            SchemaField("AllowsArbitraryLoadsForMedia", .bool),
            SchemaField("AllowsLocalNetworking", .bool),
            SchemaField("ExceptionDomains", .freeform),
        ])),
        SchemaField("InfoPlist", .freeform),
        SchemaField("Distribution", .choice(MacOSDistribution.allCases.map(\.rawValue))),
        SchemaField("Capabilities", .dictionary(MacOSCapabilities.schema)),
        SchemaField("PrivacyManifest", .stringOrDictionary([
            SchemaField("Tracking", .bool),
            SchemaField("TrackingDomains", .stringList),
            SchemaField("CollectedDataTypes", .dictionaryList([
                SchemaField("Type", .string),
                SchemaField("Linked", .bool),
                SchemaField("Tracking", .bool),
                SchemaField("Purposes", .stringList),
            ])),
            SchemaField("AccessedAPITypes", .freeform),
        ])),
        SchemaField("Signature", .dictionary([
            SchemaField("Identity", .string),
            SchemaField("Entitlements", .string),
            SchemaField("HardenedRuntime", .bool),
            SchemaField("Timestamp", .bool),
            SchemaField("ProvisioningProfile", .string),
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
        SchemaField("InstallerPackage", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("Identity", .string),
        ])),
        SchemaField("DiskImage", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("VolumeName", .string),
            SchemaField("ApplicationsLink", .bool),
            SchemaField("Copy", .stringList),
        ])),
        SchemaField("ZipArchive", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("Level", .integer),
        ])),
    ]

    /// Schema fields for `WindowsExeFolder`.
    static let windowsExeFolder: [SchemaField] = [
        SchemaField("Ico", .string),
        SchemaField("ExecutableName", .string),
        SchemaField("Architectures", .choiceList(WindowsArchitecture.allCases.map(\.rawValue))),
        SchemaField("Packaging", .choice(Packaging.allCases.map(\.rawValue))),
        SchemaField("WrappeCompressionLevel", .integer),
        SchemaField("AddVisualC++Runtime", .bool),
        SchemaField("Console", .bool),
        SchemaField("DPIAwareness", .choice(WindowsExeFolderOptions.DPIAwareness.allCases.map(\.rawValue))),
        SchemaField("CompanyName", .string),
        SchemaField("FileDescription", .string),
        SchemaField("Signature", .dictionary([
            SchemaField("Thumbprint", .string),
            SchemaField("Subject", .string),
            SchemaField("MachineStore", .bool),
            SchemaField("File", .string),
            SchemaField("Password", .string),
            SchemaField("ArtifactSigning", .dictionary([
                SchemaField("Metadata", .string),
                SchemaField("Dlib", .string),
            ])),
            SchemaField("Timestamp", .bool),
            SchemaField("TimestampServer", .string),
        ])),
        SchemaField("MSIX", .dictionary(WindowsMSIXOptions.schema)),
        SchemaField("ZipArchive", .dictionary([
            SchemaField("FileName", .string),
            SchemaField("Level", .choice(WindowsExeFolderOptions.ZipArchive.CompressionLevel.allCases.map(\.rawValue))),
            SchemaField("RootDirectory", .string),
        ])),
    ]

    /// Schema fields for `LinuxElfFolder`.
    static let linuxElfFolder: [SchemaField] = [
        SchemaField("ExecutableName", .string),
        SchemaField("Packaging", .choice(Packaging.allCases.map(\.rawValue))),
        SchemaField("WrappeCompressionLevel", .integer),
        SchemaField("Categories", .stringList),
        SchemaField("DesktopEntry", .freeform),
        DocumentIcons.FreeDesktop.schema,
        SchemaField("SVGIcon", .string, replacedBy: "FreeDesktopIcon.SVGIcon"),
        SchemaField("PNGIcons", .freeform, replacedBy: "FreeDesktopIcon.PNGIcons"),
        SchemaField("Flatpak", .dictionary(LinuxFlatpakOptions.schema)),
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

    /// The keys of a profile. Those of a dictionary, such as a format, are in its ``SchemaType``.
    public static let profile: [SchemaField] = [
        SchemaField("AppID", .string),
        SchemaField("Name", .string),
        SchemaField("Version", .string),
        SchemaField("BuildNumber", .integer),
        SchemaField("Product", .string),
        SchemaField("Configuration", .choice(BuildConfiguration.allCases.map(\.rawValue))),
        SchemaField("Traits", .stringListOr(["all"])),
        SchemaField("DefaultTraits", .bool),
        SchemaField("SwiftBuildFlags", .stringList),
    ] + BuildOptions.schema + [
        SchemaField("MacOSBuilding", .dictionary(MacOSBuildingOptions.schema)),
        SchemaField("LinuxBuilding", .dictionary(LinuxBuildingOptions.schema)),
        SchemaField("WindowsBuilding", .dictionary(WindowsBuildingOptions.schema)),
        SchemaField("Icon", .string),
        SchemaField("Copyright", .string),
        SchemaField("URLSchemes", .stringList),
        SchemaField("DocumentTypes", .dictionaryList(DocumentType.schema)),
        SchemaField("Licenses", .boolOrDictionary([
            SchemaField("SwiftDuetLicenses", .bool),
            SchemaField("Copy", .stringList),
        ])),
        SchemaField(FormatKey.macOSAppBundle.rawValue, .dictionary(macOSAppBundle)),
        SchemaField(FormatKey.windowsExeFolder.rawValue, .dictionary(windowsExeFolder)),
        SchemaField(FormatKey.linuxElfFolder.rawValue, .dictionary(linuxElfFolder)),
    ]

    /// Validates `mapping` against `fields`, appending warnings for unknown and deprecated keys and
    /// throwing on type mismatches.
    ///
    /// - Parameters:
    ///   - mapping: Configuration mapping to validate.
    ///   - fields: Expected field definitions.
    ///   - path: Dot-separated path prefix for diagnostics (such as `Mac.MacOSAppBundle`).
    ///   - warnings: Array receiving warnings for unrecognized and deprecated keys.
    /// - Throws: ``BundlerError`` on the first type mismatch.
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
                if let suggestion = closest(to: entry.key, among: fields.filter { $0.replacement == nil }.map(\.name)) {
                    warning += "; did you mean \(suggestion)?"
                }
                warnings.append(warning)
                continue
            }
            if let warning = field.deprecationWarning(in: mapping, path: path) {
                warnings.append(warning)
            }
            try check(entry.value, type: field.type, path: entryPath, warnings: &warnings)
        }
    }

    /// Validates a single ``ConfigValue`` against `type`.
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
            guard value.isStringList else {
                throw BundlerError("\(path) must be a list of strings")
            }
        case let .stringListOr(words):
            guard value.text.map(words.contains) ?? value.isStringList else {
                throw BundlerError("\(path) must be a list of strings, or \(words.joined(separator: " or "))")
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
        case let .boolOrDictionary(fields):
            if case let .scalar(scalar) = value, scalar.kind == .bool {
                break
            }
            guard case let .mapping(mapping) = value else {
                throw BundlerError("\(path) must be true or false, or a dictionary, not \(value.kindName)")
            }
            try check(mapping, fields: fields, path: path, warnings: &warnings)
        case let .stringOrDictionary(fields):
            if value.text != nil {
                break
            }
            guard case let .mapping(mapping) = value else {
                throw BundlerError("\(path) must be a string or a dictionary, not \(value.kindName)")
            }
            try check(mapping, fields: fields, path: path, warnings: &warnings)
        case let .dictionaryList(fields):
            guard case let .sequence(elements) = value else {
                throw BundlerError("\(path) must be a list of dictionaries, not \(value.kindName)")
            }
            for (index, element) in elements.enumerated() {
                guard case let .mapping(mapping) = element else {
                    throw BundlerError("\(path)[\(index)] must be a dictionary, not \(element.kindName)")
                }
                try check(mapping, fields: fields, path: "\(path)[\(index)]", warnings: &warnings)
            }
        case .freeform:
            guard case .mapping = value else {
                throw BundlerError("\(path) must be a dictionary, not \(value.kindName)")
            }
        }
    }

    /// Returns the closest case-insensitive match to `key` among `names` if within typo distance, or `nil`.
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

    /// Computes the Levenshtein edit distance between `first` and `second`.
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

private extension ConfigValue {
    /// Whether this value is a sequence of scalars with text.
    var isStringList: Bool {
        guard case let .sequence(elements) = self else {
            return false
        }
        return elements.allSatisfy { $0.text != nil }
    }
}
