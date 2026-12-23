// MARK: - DocumentType

/// A type of document that the application opens, from the profile's `DocumentTypes`.
///
/// Each platform knows a type by a name of its own: macOS by its uniform type identifier, Linux by its MIME type, and
/// Windows by its extensions. None is derived from another:
///
/// ```yaml
/// DocumentTypes:
///   - Name: Vending Machine Document
///     Extensions: [vending]
///     UTI: org.example.vending
///     MIMEType: application/x-vending
///     Declaration: Exported
///     Icon: Artwork/Document.png
/// ```
public struct DocumentType: Equatable, Sendable {
    /// The type's name, as people see it (such as `Vending Machine Document`).
    public var name: String
    /// File name extensions, without dots (such as `vending`).
    public var extensions: [String]
    /// Uniform type identifier, which macOS needs, or `nil`.
    public var uti: String?
    /// MIME type, which Linux needs, or `nil`.
    public var mimeType: String?
    /// Whose type it is, which decides whether the distributable declares it to the system.
    public var declaration: Declaration
    /// Identifiers of the types that this one conforms to, for its declaration on macOS.
    public var conformsTo = DocumentType.defaultConformance
    /// What the application does with the documents, on macOS.
    public var role = Role.editor
    /// The icons of the documents on each platform.
    public var icons = DocumentIcons()

    /// Whose type a document's is.
    public enum Declaration: String, CaseIterable, Sendable {
        /// The application's own format, which it declares to the system.
        case exported = "Exported"
        /// Another application's format, declared too in case that application isn't installed.
        case imported = "Imported"
        /// A type that the system already knows, only referred to.
        case system = "System"
    }

    /// What the application does with the documents of a type.
    public enum Role: String, CaseIterable, Sendable {
        /// Reads and writes them.
        case editor = "Editor"
        /// Only reads them.
        case viewer = "Viewer"
    }

    /// The conformance of a type that gives none, which Apple recommends for documents.
    public static let defaultConformance = ["public.data", "public.content"]

    /// Whether the distributable declares the type to the system, instead of only referring to it.
    var isDeclared: Bool {
        declaration != .system
    }
}

// MARK: - Reading the profile

extension DocumentType {
    /// The schema of each element of `DocumentTypes`.
    static let schema: [SchemaField] = [
        SchemaField("Name", .string),
        SchemaField("Extensions", .stringList),
        SchemaField("UTI", .string),
        SchemaField("MIMEType", .string),
        SchemaField("Declaration", .choice(Declaration.allCases.map(\.rawValue))),
        SchemaField("ConformsTo", .stringList),
        SchemaField("Role", .choice(Role.allCases.map(\.rawValue))),
    ] + DocumentIcons.schema

    /// Reads the already validated list of a profile's `DocumentTypes`.
    ///
    /// - Parameters:
    ///   - value: The list, or `nil` without the key.
    ///   - platform: The platform of the profile's format, whose identifier each type must have.
    ///   - path: Dot-separated path of the key for diagnostics (such as `Mac.DocumentTypes`).
    /// - Returns: The types, in order.
    /// - Throws: ``BundlerError`` if a type isn't valid, or if two have the same extension or identifier.
    static func types(in value: ConfigValue?, platform: Platform, path: String) throws(BundlerError) -> [DocumentType] {
        guard case let .sequence(elements)? = value else {
            return []
        }
        var types: [DocumentType] = []
        for (index, element) in elements.enumerated() {
            let elementPath = "\(path)[\(index)]"
            let type = try DocumentType(element.mapping ?? ConfigMapping(), platform: platform, path: elementPath)
            let others = types.flatMap(\.extensions).map { $0.lowercased() }
            if let repeated = type.extensions.first(where: { others.contains($0.lowercased()) }) {
                throw BundlerError("\(elementPath) has the extension \(repeated), which another type of the list has")
            }
            if let uti = type.uti, types.contains(where: { $0.uti?.lowercased() == uti.lowercased() }) {
                throw BundlerError("\(elementPath) has the UTI \(uti), which another type of the list has")
            }
            types.append(type)
        }
        return types
    }

    /// Reads an element of `DocumentTypes`.
    private init(_ values: ConfigMapping, platform: Platform, path: String) throws(BundlerError) {
        guard let name = values["Name"]?.text, !name.trimmingWhitespace().isEmpty else {
            throw BundlerError("\(path) needs Name, the type's name as people see it")
        }
        self.name = name

        extensions = []
        for fileExtension in values["Extensions"]?.texts ?? [] {
            guard Self.isValidExtension(fileExtension) else {
                throw BundlerError("""
                \(path).Extensions has "\(fileExtension)", which isn't an extension: write it without dots, wildcards \
                or spaces, such as png
                """)
            }
            if !extensions.contains(where: { $0.lowercased() == fileExtension.lowercased() }) {
                extensions.append(fileExtension)
            }
        }
        guard !extensions.isEmpty else {
            throw BundlerError("\(path) needs Extensions, with at least one, such as [png]")
        }

        guard let declaration = values["Declaration"]?.text.flatMap(Declaration.init) else {
            throw BundlerError("""
            \(path) needs Declaration: Exported for the application's own format, Imported for another \
            application's, or System for a type that the system already knows
            """)
        }
        self.declaration = declaration

        uti = values["UTI"]?.text
        if let uti {
            guard Self.isValidUTI(uti) else {
                throw BundlerError("""
                \(path).UTI is "\(uti)", which isn't a uniform type identifier: names in reverse DNS, of ASCII \
                letters, digits and -, such as org.example.document
                """)
            }
            guard declaration == .system || !Self.isReservedUTI(uti) else {
                throw BundlerError("""
                \(path).UTI is \(uti), which is Apple's and can't be declared by an application: use \
                Declaration: System
                """)
            }
        }
        else if platform == .macOS {
            throw BundlerError("\(path) needs UTI, the uniform type identifier by which macOS knows the type")
        }

        mimeType = values["MIMEType"]?.text
        if let mimeType {
            guard Self.isValidMIMEType(mimeType) else {
                throw BundlerError("""
                \(path).MIMEType is "\(mimeType)", which isn't a MIME type, such as application/x-example
                """)
            }
        }
        else if platform == .linux {
            throw BundlerError("\(path) needs MIMEType, by which Linux knows the type")
        }

        if let conformsTo = values["ConformsTo"]?.texts {
            guard !conformsTo.isEmpty else {
                throw BundlerError("\(path).ConformsTo needs at least one identifier, such as public.data")
            }
            for identifier in conformsTo where !Self.isValidUTI(identifier) {
                throw BundlerError("\(path).ConformsTo has \"\(identifier)\", which isn't a uniform type identifier")
            }
            self.conformsTo = conformsTo
        }
        role = values["Role"]?.text.flatMap(Role.init) ?? .editor
        icons = try DocumentIcons(values, declaration: declaration, path: path)
    }

    /// Whether `text` is an extension without its dot, which can be part of a glob and of a registry key's name.
    private static func isValidExtension(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F && !scalar.properties.isWhitespace
                && !#".*?[]/\:"<>|"#.unicodeScalars.contains(scalar)
        }
    }

    /// Whether `text` is two or more names of ASCII letters, digits and `-`, separated by full stops.
    private static func isValidUTI(_ text: String) -> Bool {
        let names = text.split(separator: ".", omittingEmptySubsequences: false)
        return names.count >= 2 && names.allSatisfy { name in
            !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    /// Whether `uti` is in a domain that Apple reserves, in which applications can't declare types.
    private static func isReservedUTI(_ uti: String) -> Bool {
        ["public.", "dyn.", "com.apple."].contains { uti.lowercased().hasPrefix($0) }
    }

    /// Whether `text` is a type and a subtype with the names that RFC 6838 allows, without parameters.
    private static func isValidMIMEType(_ text: String) -> Bool {
        let names = text.split(separator: "/", omittingEmptySubsequences: false)
        return names.count == 2 && names.allSatisfy { name in
            guard let first = name.first, first.isASCII, first.isLetter || first.isNumber else {
                return false
            }
            return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "!#$&-^_.+".contains($0)) }
        }
    }
}

// MARK: - macOS

extension DocumentType {
    /// The keys of `Info.plist` for `types`: `CFBundleDocumentTypes`, and the declarations of the types that the
    /// system may not know. Empty without types.
    ///
    /// - Parameter types: The profile's types, each with a ``uti``.
    static func infoPlistKeys(for types: [DocumentType]) -> [String: Any] {
        guard !types.isEmpty else {
            return [:]
        }
        var keys: [String: Any] = [
            "CFBundleDocumentTypes": types.map { type in
                var keys: [String: Any] = [
                    "CFBundleTypeName": type.name,
                    "CFBundleTypeRole": type.role.rawValue,
                    "LSHandlerRank": type.declaration == .exported ? "Owner" : "Default",
                    "LSItemContentTypes": [type.uti ?? ""],
                ]
                keys["CFBundleTypeIconFile"] = type.icnsName
                return keys
            },
        ]
        for (declaration, key) in [
            (Declaration.exported, "UTExportedTypeDeclarations"),
            (Declaration.imported, "UTImportedTypeDeclarations"),
        ] {
            let declared = types.filter { $0.declaration == declaration }
            if !declared.isEmpty {
                keys[key] = declared.map(\.typeDeclaration)
            }
        }
        return keys
    }

    /// The declaration of the type for `Info.plist`.
    private var typeDeclaration: [String: Any] {
        var tags = ["public.filename-extension": extensions]
        if let mimeType {
            tags["public.mime-type"] = [mimeType]
        }
        var keys: [String: Any] = [
            "UTTypeIdentifier": uti ?? "",
            "UTTypeDescription": name,
            "UTTypeConformsTo": conformsTo,
            "UTTypeTagSpecification": tags,
        ]
        keys["UTTypeIconFile"] = icnsName
        if let layers = icons.macOSLayers {
            var icons: [String: String] = [:]
            icons["UTTypeIconBackgroundName"] = layers.background.map { _ in assetName("Background") }
            icons["UTTypeIconBadgeName"] = layers.image.map { _ in assetName("Image") }
            icons["UTTypeIconText"] = layers.text
            keys["UTTypeIcons"] = icons
        }
        return keys
    }

    /// The name of what the bundle has for the type's icon, without an extension. No other type has the same, because
    /// no two have the same extension.
    var iconName: String {
        "Document-" + (extensions.first ?? "")
    }

    /// The name of the type's `.icns` file in the bundle's resources, or `nil` if macOS makes the icon.
    var icnsName: String? {
        icons.macOSFile.map { _ in iconName + ".icns" }
    }

    /// The name in the bundle's asset catalogue of the image that `MacOSIcon` has in `key`.
    func assetName(_ key: String) -> String {
        "\(iconName)-\(key)"
    }
}

// MARK: - Windows

extension DocumentType {
    /// The number of the first type's icon in the executable's resources. The application's is 1, because Windows shows
    /// for an executable the icon with the lowest number.
    private static let firstIconID = 101

    /// The numbers of the icons of `types` in the executable's resources, in order, with `nil` for those without one.
    static func iconIDs(of types: [DocumentType]) -> [Int?] {
        types.enumerated().map { index, type in
            type.icons.windowsFile.map { _ in firstIconID + index }
        }
    }
}

// MARK: - Linux

extension DocumentType {
    /// The icon of the type's documents in hicolor, or `nil` without one.
    ///
    /// On Linux an icon belongs to the MIME type, whatever opens the documents, so `Icon` isn't for a type that the
    /// system already knows, which has the theme's: only `FreeDesktopIcon` gives it another.
    ///
    /// - Parameter path: Path of the type in the profile for diagnostics (such as `DocumentTypes[0]`).
    func hicolorIcon(path: String) -> HicolorIcon? {
        guard let mimeType else {
            return nil
        }
        // The name by which the desktop looks for the icon, as the specification of shared MIME-info says.
        let name = String(mimeType.map { $0 == "/" ? "-" : $0 })
        if let own = icons.freeDesktop {
            return HicolorIcon(
                context: .mimeTypes,
                name: name,
                svg: own.svg.map { ("\(path).FreeDesktopIcon", $0) },
                pngs: own.pngs,
                pngsKey: "\(path).FreeDesktopIcon.PNGIcons"
            )
        }
        guard isDeclared, let icon = icons.shared else {
            return nil
        }
        return HicolorIcon(
            context: .mimeTypes,
            name: name,
            source: ("\(path).Icon", icon),
            madeSizes: HicolorIcon.standardSizes
        )
    }

    /// The file of freedesktop.org's shared MIME-info database that declares those of `types` that the system may not
    /// know, or `nil` if there are none.
    ///
    /// - Parameter types: The profile's types, each with a ``mimeType``.
    static func sharedMIMEInfo(for types: [DocumentType]) -> String? {
        let declared = types.filter(\.isDeclared)
        guard !declared.isEmpty else {
            return nil
        }
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
        
        """
        for type in declared {
            xml += "  <mime-type type=\"\(escapeXML(type.mimeType ?? ""))\">\n"
            xml += "    <comment>\(escapeXML(type.name))</comment>\n"
            if let icon = type.hicolorIcon(path: "") {
                // Desktops look for both this name and the type's own in the user's theme before hicolor, where the
                // icon is. Without this one, they'd find the theme's application-x-generic first.
                xml += "    <generic-icon name=\"\(escapeXML(icon.name))\"/>\n"
            }
            for fileExtension in type.extensions {
                // In lower case, a glob matches names in any case.
                xml += "    <glob pattern=\"*.\(escapeXML(fileExtension.lowercased()))\"/>\n"
            }
            xml += "  </mime-type>\n"
        }
        return xml + "</mime-info>\n"
    }

    /// Escapes `text` for an XML element or attribute, leaving out the control characters that XML can't have.
    private static func escapeXML(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "\u{0}" ..< "\u{9}", "\u{B}" ..< "\u{D}", "\u{E}" ..< "\u{20}", "\u{FFFE}", "\u{FFFF}": break
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}
