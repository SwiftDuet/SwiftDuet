import PathWorks

// MARK: - DocumentIcons

/// The icons of a type of document, from the keys of an element of the profile's `DocumentTypes`.
///
/// `Icon` serves every platform. A platform's own key, which can have a more elaborate icon, replaces it there:
///
/// ```yaml
/// Icon: Artwork/Document.png
/// MacOSIcon:
///   Background: Artwork/Background.png
///   Image: Artwork/Image.png
///   Text: Vending
/// WindowsIcon: Artwork/Document.ico
/// FreeDesktopIcon: Artwork/Document.svg
/// ```
///
/// Without either, the documents have the icon that the system gives them.
public struct DocumentIcons: Equatable, Sendable {
    /// `Icon`: path to a PNG for the platforms without a key of their own, or `nil`.
    public var shared: String?
    /// `MacOSIcon`, or `nil` for ``shared``.
    public var macOS: MacOS?
    /// `WindowsIcon`: path to an `.ico` file, or `nil` for ``shared``.
    public var windows: String?
    /// `FreeDesktopIcon`, or `nil` for ``shared``.
    public var freeDesktop: FreeDesktop?

    /// The ways of giving macOS an icon.
    public enum MacOS: Equatable, Sendable {
        /// `auto`: the icon that macOS makes by itself, from the application's icon and the extension.
        case automatic
        /// Path to an `.icns` file, which macOS shows as it is.
        case icns(String)
        /// Layers that macOS draws on a page of its own.
        case layers(Layers)
    }

    /// The layers of an icon that macOS composes, of which there's at least one.
    ///
    /// macOS draws only those given, except that ``text`` alone goes under the application's icon.
    public struct Layers: Equatable, Sendable {
        /// Path to the PNG that fills the page, or `nil`.
        public var background: String?
        /// Path to the PNG in the middle of the page, or `nil`.
        public var image: String?
        /// Text at the bottom of the page, or `nil`.
        public var text: String?
    }

    /// An icon for hicolor, freedesktop.org's fallback icon theme, with an SVG, PNGs, or both.
    public struct FreeDesktop: Equatable, Sendable {
        /// Path to the SVG installed as the scalable icon, or `nil`.
        public var svg: String?
        /// Paths to the PNGs drawn for particular sizes, by size in pixels.
        public var pngs: [Int: String] = [:]
    }
}

// MARK: - Reading the profile

extension DocumentIcons {
    /// The schema of the icons' keys in each element of `DocumentTypes`.
    static let schema: [SchemaField] = [
        SchemaField("Icon", .string),
        SchemaField("MacOSIcon", .stringOrDictionary([
            SchemaField("Background", .string),
            SchemaField("Image", .string),
            SchemaField("Text", .string),
        ])),
        SchemaField("WindowsIcon", .string),
        FreeDesktop.schema,
    ]

    /// Reads the icons of an already validated element of `DocumentTypes`.
    ///
    /// - Parameters:
    ///   - values: The element.
    ///   - declaration: Whose type it is, because macOS takes layers only with the type's declaration.
    ///   - path: Dot-separated path of the element for diagnostics (such as `Mac.DocumentTypes[0]`).
    /// - Throws: ``BundlerError`` if a key doesn't have what its platform takes.
    init(_ values: ConfigMapping, declaration: DocumentType.Declaration, path: String) throws(BundlerError) {
        shared = try Self.file("Icon", in: values, path: path, kind: "a PNG")
        macOS = try values["MacOSIcon"].map { value throws(BundlerError) in
            try MacOS(value, declaration: declaration, path: "\(path).MacOSIcon")
        }
        windows = try Self.file("WindowsIcon", in: values, path: path, kind: "an .ico file", fileExtension: ".ico")
        freeDesktop = try values["FreeDesktopIcon"].map { value throws(BundlerError) in
            try FreeDesktop(value, path: "\(path).FreeDesktopIcon")
        }
    }

    /// Returns the path that `key` has in `values`, or `nil` without the key.
    ///
    /// - Throws: ``BundlerError``, saying that it must be the path of `kind`, if it's empty or hasn't `fileExtension`.
    fileprivate static func file(
        _ key: String,
        in values: ConfigMapping,
        path: String,
        kind: String,
        fileExtension: String = ""
    ) throws(BundlerError) -> String? {
        guard let file = values[key]?.text else {
            return nil
        }
        guard !file.isEmpty, file.lowercased().hasSuffix(fileExtension) else {
            throw BundlerError("\(path).\(key) must be the path of \(kind)")
        }
        return file
    }
}

private extension DocumentIcons.MacOS {
    /// Reads `MacOSIcon`: `auto`, an `.icns` file or a dictionary of layers.
    init(
        _ value: ConfigValue,
        declaration: DocumentType.Declaration,
        path: String
    ) throws(BundlerError) {
        if value.text == "auto" {
            self = .automatic
            return
        }
        if let file = value.text, file.lowercased().hasSuffix(".icns") {
            self = .icns(file)
            return
        }
        var layers = DocumentIcons.Layers()
        if let mapping = value.mapping {
            layers.background = try DocumentIcons.file("Background", in: mapping, path: path, kind: "a PNG")
            layers.image = try DocumentIcons.file("Image", in: mapping, path: path, kind: "a PNG")
            layers.text = mapping["Text"]?.text
        }
        guard layers != DocumentIcons.Layers() else {
            throw BundlerError("""
            \(path) must be auto, the path of an .icns file, or a dictionary with Background, Image or Text
            """)
        }
        guard declaration != .system else {
            throw BundlerError("""
            \(path) has layers, which macOS takes only from a type's declaration, and a type with Declaration: System \
            has none: give it an .icns file, or auto
            """)
        }
        self = .layers(layers)
    }
}

extension DocumentIcons.FreeDesktop {
    /// The schema of `FreeDesktopIcon`, in each element of `DocumentTypes` and in `LinuxElfFolder`.
    static let schema = SchemaField("FreeDesktopIcon", .stringOrDictionary([
        SchemaField("SVGIcon", .string),
        SchemaField("PNGIcons", .freeform),
    ]))

    /// Reads `FreeDesktopIcon`: an `.svg` file, or a dictionary with `SVGIcon`, `PNGIcons` or both.
    ///
    /// - Parameters:
    ///   - value: The key's value.
    ///   - path: Dot-separated path of the key for diagnostics (such as `Linux.LinuxElfFolder.FreeDesktopIcon`).
    /// - Throws: ``BundlerError`` if the value has none of those forms.
    init(_ value: ConfigValue, path: String) throws(BundlerError) {
        if let file = value.text, file.lowercased().hasSuffix(".svg") {
            svg = file
            return
        }
        if let mapping = value.mapping {
            svg = try DocumentIcons.file(
                "SVGIcon",
                in: mapping,
                path: path,
                kind: "an .svg file",
                fileExtension: ".svg"
            )
            pngs = try LinuxElfFolderOptions.pngIcons(mapping["PNGIcons"], path: "\(path).PNGIcons")
        }
        guard svg != nil || !pngs.isEmpty else {
            throw BundlerError(
                "\(path) must be the path of an .svg file, or a dictionary with SVGIcon, PNGIcons or both"
            )
        }
    }
}

// MARK: - What each platform gets

extension DocumentIcons {
    /// The file of a whole icon, and the key that names it.
    struct File: Equatable {
        /// The key in the element of `DocumentTypes`.
        let key: String
        /// The file's path, relative to the configuration file.
        let path: String
        /// Whether it's the PNG of `Icon`, which each platform converts, instead of a file in the platform's format.
        let isPNG: Bool
    }

    /// The whole icon for macOS, or `nil` if macOS makes it, by itself or from ``macOSLayers``.
    var macOSFile: File? {
        switch macOS {
        case let .icns(path)?: File(key: "MacOSIcon", path: path, isPNG: false)
        case .automatic?, .layers?: nil
        case nil: shared.map { File(key: "Icon", path: $0, isPNG: true) }
        }
    }

    /// The layers from which macOS makes the icon, or `nil`.
    var macOSLayers: Layers? {
        guard case let .layers(layers)? = macOS else {
            return nil
        }
        return layers
    }

    /// The icon for Windows, or `nil` without one.
    var windowsFile: File? {
        windows.map { File(key: "WindowsIcon", path: $0, isPNG: false) }
            ?? shared.map { File(key: "Icon", path: $0, isPNG: true) }
    }
}

extension DocumentIcons.Layers {
    /// An image of the layers, which goes in the bundle's asset catalogue.
    struct Image: Equatable {
        /// The key in `MacOSIcon`, which also ends the image's name in the catalogue.
        let key: String
        /// The PNG's path, relative to the configuration file.
        let path: String
        /// The sizes in points that Apple asks for, each made for both scales.
        let sizes: [Int]
    }

    /// The images: the background, as large as the icon, and the one in the middle, of half its size.
    var images: [Image] {
        [
            background.map { Image(key: "Background", path: $0, sizes: [16, 32, 128, 256, 512]) },
            image.map { Image(key: "Image", path: $0, sizes: [16, 32, 128, 256]) },
        ].compactMap(\.self)
    }
}
