import WindowsIdentity

// MARK: - DocumentType

/// A type of document that the application opens, as Windows registers it.
///
/// Give the application's types to ``Desktop/documentTypes`` before ``Desktop/run(prewarmsWebView:)``, usually from the
/// `AppIdentity` that `sd-cli bundle` writes from the profile's `DocumentTypes`:
///
/// ```swift
/// Desktop.shared.applicationID = AppIdentity.appID
/// Desktop.shared.documentTypes = AppIdentity.documentTypes.map(DocumentType.init)
/// ```
///
/// Or write them in the code:
///
/// ```swift
/// Desktop.shared.documentTypes = [
///     DocumentType("Vending Machine Document", extensions: ["vending"], mimeType: "application/x-vending"),
/// ]
/// ```
public struct DocumentType: Sendable, Hashable {
    /// The type's name, as people see it, such as `"Vending Machine Document"`.
    public let name: String

    /// The file name extensions of the type's documents, without a leading dot, such as `vending`.
    public let extensions: [String]

    /// The type's MIME type, such as `application/x-vending`, or `nil`.
    public let mimeType: String?

    /// The identifier of the icon of the type's documents in the executable's resources, or `nil` for Windows's
    /// generic icon.
    ///
    /// `sd-cli bundle` puts the icons of the profile's `DocumentTypes` in the executable, and their identifiers in
    /// `AppIdentity`. An executable that comes straight from `swift build` doesn't have them.
    public let iconID: UInt16?

    /// Creates a document type.
    ///
    /// Write extensions without a dot or wildcard (`png`, not `.png` or `*.png`). Passing any other extension is a
    /// programming error and is omitted in release builds.
    ///
    /// - Parameters:
    ///   - name: The type's name, as people see it.
    ///   - extensions: The file name extensions of the type's documents.
    ///   - mimeType: The type's MIME type, or `nil`.
    ///   - iconID: The identifier of the documents' icon in the executable's resources, or `nil`.
    public init(_ name: String, extensions: [String], mimeType: String? = nil, iconID: UInt16? = nil) {
        self.name = name
        self.mimeType = mimeType
        self.iconID = iconID
        self.extensions = extensions.filter { fileExtension in
            let isValid = !fileExtension.isEmpty
                && !fileExtension.contains { ".*?/\\".contains($0) || $0.isWhitespace }
            if !isValid {
                programmingError(
                    "the document type '\(name)' has the extension '\(fileExtension)': write extensions without dots, "
                        + "wildcards or spaces, such as 'png'"
                )
            }
            return isValid
        }
    }

    /// Creates a document type from an element of `AppIdentity.documentTypes`, which `sd-cli bundle` writes.
    ///
    /// ```swift
    /// Desktop.shared.documentTypes = AppIdentity.documentTypes.map(DocumentType.init)
    /// ```
    ///
    /// - Parameter values: The type's name, extensions, MIME type and icon.
    public init(_ values: (name: String, extensions: [String], mimeType: String?, iconID: UInt16?)) {
        self.init(
            values.name,
            extensions: values.extensions,
            mimeType: values.mimeType,
            iconID: values.iconID
        )
    }
}

// MARK: - ProgID

/// The identifiers by which Windows knows the application's document types, shared across platforms so that unit tests
/// run everywhere.
enum ProgID {
    /// The longest identifier that Windows allows.
    static let maximumLength = 39

    /// The identifier of the document type whose first extension is `fileExtension`.
    ///
    /// It's the application's identifier followed by the extension, such as `org.example.Editor.vending`. Windows
    /// allows only 39 characters, letters, digits and full stops, so a longer one, or one with other characters, is a
    /// digest of it instead. It's always the same for the same application and extension, because it stays in the
    /// registry between runs.
    ///
    /// - Parameters:
    ///   - applicationID: The application's valid identifier.
    ///   - fileExtension: The extension, without its dot.
    static func make(applicationID: String, fileExtension: String) -> String {
        let identifier = "\(applicationID).\(fileExtension)"
        let isAllowed = identifier.count <= maximumLength && identifier.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == ".")
        }
        // The registry's names are the same in any case, and so must their digests be.
        return isAllowed ? identifier : "SwiftDuet." + Digest.hex(Digest.fnv1a(identifier.lowercased(), seed: 0))
    }
}
