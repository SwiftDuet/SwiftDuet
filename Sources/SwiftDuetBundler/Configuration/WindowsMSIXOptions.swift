// MARK: - WindowsMSIXOptions

/// Options of the MSIX package that holds a Windows folder (`WindowsExeFolder.MSIX`).
///
/// ```yaml
/// MSIX:
///   FileName: Example.msixbundle
///   Distribution: Sideload
///   Publisher: CN=Example Ltd, C=PT
/// ```
public struct WindowsMSIXOptions: Equatable, Sendable {
    /// Package file name inside the output directory, whose extension tells what it is: an `.msix` is for one
    /// architecture, and an `.msixbundle` holds the package of each.
    public var fileName: String
    /// How the package reaches its users.
    public var distribution: Distribution
    /// The publisher's distinguished name, such as `CN=Example Ltd, C=PT`.
    public var publisher: String
    /// The publisher's name, as people see it.
    public var publisherDisplayName: String
    /// The package's name, which identifies it with the publisher, or `nil` for the profile's `AppID`.
    public var identityName: String?
    /// The application's description, or `nil` for `FileDescription` or the profile's `Name`.
    public var description: String?
    /// The oldest version of Windows on which the package can be installed, as four numbers.
    public var minimumSystemVersion: String

    /// How a package reaches its users, which decides its version and whether it's signed.
    public enum Distribution: String, CaseIterable, Sendable {
        /// Outside the Microsoft Store: signed with the profile's `Signature`, which Windows requires.
        case sideload = "Sideload"
        /// On the Microsoft Store, which signs the package, and keeps the last number of its version for itself.
        case store = "Store"
    }

    /// The oldest version that a package can ask for: Windows 10, version 2004, the first to know the attributes with
    /// which the manifest says that the application is an ordinary desktop one.
    public static let lowestSystemVersion = "10.0.19041.0"

    /// Whether the file is an `.msixbundle`, instead of an `.msix`.
    public var isBundle: Bool {
        fileName.lowercased().hasSuffix(".msixbundle")
    }
}

// MARK: - Reading the profile

extension WindowsMSIXOptions {
    /// The schema of `MSIX`.
    static let schema: [SchemaField] = [
        SchemaField("FileName", .string),
        SchemaField("Distribution", .choice(Distribution.allCases.map(\.rawValue))),
        SchemaField("Publisher", .string),
        SchemaField("PublisherDisplayName", .string),
        SchemaField("IdentityName", .string),
        SchemaField("Description", .string),
        SchemaField("MinimumSystemVersion", .string),
    ]

    /// Parses a validated `WindowsExeFolder.MSIX` mapping.
    ///
    /// - Parameters:
    ///   - values: MSIX mapping entries.
    ///   - companyName: The format's `CompanyName`, which `PublisherDisplayName` defaults to.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Windows.WindowsExeFolder.MSIX`).
    /// - Throws: ``BundlerError`` if a required key is missing, or a value can't go in a package's manifest.
    init(_ values: ConfigMapping, companyName: String?, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.fileName(
            ofThe: "package",
            of: values,
            path: path,
            platform: .windows,
            example: "MyApp.msixbundle"
        )
        guard [".msix", ".msixbundle"].contains(where: fileName.lowercased().hasSuffix) else {
            throw BundlerError("""
            \(path).FileName is \(fileName), which must end in .msix, for one architecture, or .msixbundle, for one or \
            more
            """)
        }
        distribution = values["Distribution"]?.text.flatMap(Distribution.init) ?? .sideload

        guard let publisher = values["Publisher"]?.text else {
            throw BundlerError("""
            \(path) needs Publisher: the subject of the certificate that signs the package, such as CN=Example Ltd, \
            C=PT, or, for the Store, the one that Partner Center gives
            """)
        }
        guard Self.isDistinguishedName(publisher) else {
            throw BundlerError("""
            \(path).Publisher is "\(publisher)", which isn't a distinguished name, such as CN=Example Ltd, C=PT
            """)
        }
        self.publisher = publisher

        guard let publisherDisplayName = values["PublisherDisplayName"]?.text ?? companyName else {
            throw BundlerError("""
            \(path) needs PublisherDisplayName, the publisher's name as people see it, or CompanyName
            """)
        }
        self.publisherDisplayName = publisherDisplayName
        identityName = values["IdentityName"]?.text
        description = values["Description"]?.text
        for (key, text, limit) in [
            ("PublisherDisplayName", publisherDisplayName, 256),
            ("Description", description ?? "-", 2048),
        ] {
            try Self.checkText(text, limit: limit, key: "\(path).\(key)")
        }
        if let identityName {
            try Self.checkIdentityName(identityName, key: "\(path).IdentityName")
        }

        minimumSystemVersion = values["MinimumSystemVersion"]?.text ?? Self.lowestSystemVersion
        guard let numbers = Self.numbers(ofSystemVersion: minimumSystemVersion) else {
            throw BundlerError("""
            \(path).MinimumSystemVersion is \(minimumSystemVersion), which isn't a version of Windows: four numbers, \
            such as 10.0.22000.0
            """)
        }
        let lowest = Self.numbers(ofSystemVersion: Self.lowestSystemVersion) ?? []
        guard !numbers.lexicographicallyPrecedes(lowest) else {
            throw BundlerError("""
            \(path).MinimumSystemVersion is \(minimumSystemVersion), but the package needs \
            \(Self.lowestSystemVersion), Windows 10, version 2004, or later
            """)
        }
    }

    /// Throws unless `text` can be a text that people see in the manifest: not empty, without spaces around it or
    /// control characters, and of at most `limit` characters.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - limit: The most characters that the manifest allows.
    ///   - key: Path of the key that the text comes from, for the message.
    /// - Throws: ``BundlerError`` if it can't.
    static func checkText(_ text: String, limit: Int, key: String) throws(BundlerError) {
        guard !text.isEmpty, text.trimmingWhitespace() == text, text.utf16.count <= limit,
              text.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) else {
            throw BundlerError("""
            \(key) must have 1 to \(limit) characters in a single line, without spaces around them, to go in an MSIX \
            package
            """)
        }
    }

    /// Throws unless `name` can be the name of a package's identity.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - key: Path of the key that the name comes from, for the message.
    /// - Throws: ``BundlerError`` if it can't.
    static func checkIdentityName(_ name: String, key: String) throws(BundlerError) {
        guard (3 ... 50).contains(name.count),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }),
              !name.hasSuffix(".") else {
            throw BundlerError("""
            \(key) is \(name), which can't identify an MSIX package: use 3 to 50 ASCII letters, digits, . and -, \
            without a . at the end
            """)
        }
    }

    /// Whether `text` begins as a distinguished name does, with one of the attributes that a manifest allows. The rest
    /// is left to `makeappx`, since only the certificate can tell whether the name is right.
    private static func isDistinguishedName(_ text: String) -> Bool {
        let parts = text.split(separator: "=", maxSplits: 1)
        let attributes = ["CN", "L", "O", "OU", "E", "C", "S", "STREET", "T", "G", "I", "SN", "DC", "SERIALNUMBER"]
        return parts.count == 2 && (attributes.contains(String(parts[0])) || parts[0].hasPrefix("OID."))
            && text.trimmingWhitespace() == text
    }

    /// The four numbers of a version of Windows, or `nil` if `text` isn't one.
    private static func numbers(ofSystemVersion text: String) -> [UInt16]? {
        let numbers = text.split(separator: ".", omittingEmptySubsequences: false).map { UInt16($0) }
        let known = numbers.compactMap(\.self)
        return numbers.count == 4 && known.count == 4 ? known : nil
    }
}
