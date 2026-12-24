import Foundation
import PathWorks
import WindowsIdentity

// MARK: - MSIX

/// The MSIX package that holds the finished folder, or the bundle of packages that holds one for each architecture.
///
/// ``Bundler`` assembles each folder in a temporary directory, and the output directory gets the package instead:
///
/// ```text
/// folder (x86_64) → images, resources.pri and AppxManifest.xml → Example-x86_64.msix ┐
/// folder (arm64)  → images, resources.pri and AppxManifest.xml → Example-arm64.msix  ┴→ Example.msixbundle → signed
/// ```
///
/// What an application writes in the registry from a package is private to it, so the manifest declares what SwiftDuet
/// otherwise registers at run time: the URL schemes, the document types, and the class that receives the clicks on the
/// notifications (see ``ToastActivator``).
extension WindowsExeFolder {
    /// The file name of the package or bundle, or `nil` without `MSIX`.
    var containerFileName: String? {
        options.msix?.fileName
    }

    /// Makes the package of each folder, and the bundle that holds them if the profile asks for one, and signs the
    /// result, unless it's for the Store.
    ///
    /// - Parameters:
    ///   - distributables: The finished folders, one for each architecture.
    ///   - path: Where to write the package or bundle, in a directory that exists.
    /// - Throws: ``BundlerError`` if a tool fails.
    func makeContainer(of distributables: [AssembledDistributable], at path: String) throws(BundlerError) {
        guard let msix = options.msix, let first = distributables.first else {
            return
        }
        let context = first.context
        let version = try Self.packageVersion(context.version, buildNumber: profile.buildNumber, for: msix.distribution)
        let images = context.temporaryDirectory.appendingPathComponent("PackageImages")
        try makePackageImages(in: images, context: context)

        let packages = context.temporaryDirectory.appendingPathComponent("Packages")
        try FileSystem.createDirectory(packages)
        let makeappx = context.toolbox.path(of: .makeappx)
        let architectures = options.architectures.isEmpty ? [.host] : options.architectures
        for (architecture, distributable) in zip(architectures, distributables) {
            let folder = distributable.path
            for name in try FileSystem.contents(of: images) {
                try FileSystem.copy(images.appendingPathComponent(name), to: folder.appendingPathComponent(name))
            }
            let manifest = packageManifest(
                msix,
                executable: executableName(of: context.product) + ".exe",
                version: version,
                architecture: architecture
            )
            try FileSystem.write(Data(manifest.utf8), to: folder.appendingPathComponent("AppxManifest.xml"))
            let name = architecture.naming(msix.fileName.separateExtension.base + ".msix")
            let package = msix.isBundle ? packages.appendingPathComponent(name) : path
            try Subprocess.run(makeappx, Self.packArguments(folder: folder, package: package))
            context.report(.progress("Packed the folder for \(architecture.rawValue) into \(package.fileName)"))
        }
        if msix.isBundle {
            try Subprocess.run(makeappx, Self.bundleArguments(packages: packages, version: version, bundle: path))
            context.report(.progress("Made the bundle \(msix.fileName)"))
        }

        switch msix.distribution {
        case .sideload:
            guard let signature = options.signature else {
                return
            }
            do {
                // The signature of a bundle covers its packages, which signtool signs too.
                try runSigntool(on: [path], with: signature, context: context)
            }
            catch {
                throw BundlerError("""
                \(error.message)
                If the certificate works for the executable, its subject may not be MSIX.Publisher, \
                \(msix.publisher), which must be the same
                """)
            }
        case .store:
            context.report(.progress("Left \(msix.fileName) unsigned, because the Store signs it"))
        }
    }

    /// `makeappx`'s arguments to pack `folder` into `package`.
    static func packArguments(folder: String, package: String) -> [String] {
        ["pack", "/o", "/h", "SHA256", "/d", windowsPath(folder), "/p", windowsPath(package)]
    }

    /// `makeappx`'s arguments to make `bundle` from the packages in the directory `packages`. Without a version, the
    /// bundle would have one made from the date.
    static func bundleArguments(packages: String, version: String, bundle: String) -> [String] {
        ["bundle", "/o", "/bv", version, "/d", windowsPath(packages), "/p", windowsPath(bundle)]
    }

    // MARK: Checks

    /// Warnings about a package that not every PC can run.
    var packageWarnings: [String] {
        guard let msix = options.msix, msix.distribution == .sideload, !copiesVisualCPlusPlusRuntime else {
            return []
        }
        return ["""
        \(profile.name) makes a package to sideload that needs Microsoft's VCLibs package, which Windows doesn't \
        install with it: set AddVisualC++Runtime: true to have the Visual C++ runtime in the package
        """]
    }

    /// Checks that the profile's values can go in the package's manifest, so that `makeappx` doesn't refuse them after
    /// the build.
    ///
    /// - Parameter version: Expanded application version.
    /// - Throws: ``BundlerError`` if a value can't.
    func checkPackageValues(version: AppVersion) throws(BundlerError) {
        guard let msix = options.msix else {
            return
        }
        let key = "\(profile.name).\(FormatKey.windowsExeFolder.rawValue)"
        guard profile.icon != nil else {
            throw BundlerError("\(key).MSIX needs the profile's Icon, a PNG from which to make the package's images")
        }
        guard !isPacked else {
            throw BundlerError("""
            \(key) has MSIX and Packaging: static in a debug build, which wrappe would pack, and a package can't have \
            it: use Packaging: copy
            """)
        }
        if msix.identityName == nil {
            try WindowsMSIXOptions.checkIdentityName(profile.appID, key: "\(key).MSIX.IdentityName, by default AppID,")
        }
        try WindowsMSIXOptions.checkText(profile.displayName, limit: 256, key: "\(profile.name).Name")
        if let description = options.fileDescription, msix.description == nil {
            try WindowsMSIXOptions.checkText(description, limit: 2048, key: "\(key).FileDescription")
        }
        for scheme in profile.urlSchemes where !(2 ... 39).contains(scheme.count) {
            throw BundlerError("""
            \(profile.name).URLSchemes has \(scheme), but in an MSIX package they have 2 to 39 characters
            """)
        }
        for (index, type) in profile.documentTypes.enumerated() {
            for fileExtension in type.extensions where fileExtension.contains("%") || fileExtension.utf16.count > 63 {
                throw BundlerError("""
                \(profile.name).DocumentTypes[\(index)].Extensions has \(fileExtension), but in an MSIX package they \
                have at most 63 characters, without %
                """)
            }
            try WindowsMSIXOptions.checkText(type.name, limit: 256, key: "\(profile.name).DocumentTypes[\(index)].Name")
        }
        _ = try Self.packageVersion(version, buildNumber: profile.buildNumber, for: msix.distribution)
    }

    /// The four numbers of the package's version: those of the executable or, for the Store, which keeps the last one
    /// for itself, with a zero there.
    ///
    /// - Parameters:
    ///   - version: Expanded application version.
    ///   - buildNumber: Optional profile build number.
    ///   - distribution: How the package reaches its users.
    /// - Returns: The version, such as `1.2.3.0`.
    /// - Throws: ``BundlerError`` if a number exceeds `65535`, or if the first is zero for the Store.
    static func packageVersion(
        _ version: AppVersion,
        buildNumber: Int?,
        for distribution: WindowsMSIXOptions.Distribution
    ) throws(BundlerError) -> String {
        var numbers = try fileVersion(version, buildNumber: buildNumber)
        if distribution == .store {
            guard numbers[0] > 0 else {
                throw BundlerError("the version is \(version.numeric), but the Store takes none that begins with 0")
            }
            numbers[3] = 0
        }
        return numbers.map(String.init).joined(separator: ".")
    }

    // MARK: Images

    /// An image of the package, in one of the sizes from which Windows chooses.
    struct PackageImage: Equatable {
        /// File name in `Assets`, whose qualifiers tell `makepri` when to use it.
        let name: String
        /// Width and height in pixels.
        let size: Int
        /// Width and height of the icon in the middle of the image, in pixels.
        let iconSize: Int
    }

    /// The images of the application: its logo in the Store and in the installer, its tile, and its icon, for each
    /// scale of the screen; and, for the taskbar and the lists, its icon in exact sizes, with and without the plate
    /// that Windows puts behind it.
    static let applicationImages: [PackageImage] = {
        var images: [PackageImage] = []
        for scale in [100, 125, 150, 200, 400] {
            /// Rounds up a length at this scale, as Microsoft's tables do.
            func scaled(_ length: Int) -> Int {
                (length * scale + 99) / 100
            }
            images += [
                PackageImage(name: "StoreLogo.scale-\(scale).png", size: scaled(50), iconSize: scaled(50)),
                PackageImage(name: "Square150x150Logo.scale-\(scale).png", size: scaled(150), iconSize: scaled(75)),
                PackageImage(name: "Square44x44Logo.scale-\(scale).png", size: scaled(44), iconSize: scaled(44)),
            ]
        }
        for form in ["", "_altform-unplated", "_altform-lightunplated"] {
            images += targetSizeImages("Square44x44Logo", form: form)
        }
        return images
    }()

    /// The images of an icon called `name` in the exact sizes of lists and of the taskbar.
    static func targetSizeImages(_ name: String, form: String = "") -> [PackageImage] {
        iconSizes.map { PackageImage(name: "\(name).targetsize-\($0)\(form).png", size: $0, iconSize: $0) }
    }

    /// The name, without extension, of the image of the documents of the type at `index` of `DocumentTypes`.
    private static func documentImageName(_ index: Int) -> String {
        "Document-\(index + 1)"
    }

    /// Makes `Assets`, with the images of the application and of its documents, and `resources.pri`, their index, in
    /// `directory`, for the packages of every architecture.
    private func makePackageImages(in directory: String, context: AssemblyContext) throws(BundlerError) {
        let assets = directory.appendingPathComponent("Assets")
        try FileSystem.createDirectory(assets)
        if let icon = profile.icon {
            try makeImages(Self.applicationImages, from: resolve(icon), in: assets, context: context)
        }
        for (index, type) in profile.documentTypes.enumerated() {
            if let file = type.icons.windowsFile {
                let path = resolve(file.path)
                try makeImages(
                    Self.targetSizeImages(Self.documentImageName(index)),
                    // An icon file has an image for each size: the largest makes them all.
                    from: file.isPNG ? path : "\(path)[\(IconFile.largestImage(in: FileSystem.read(path)))]",
                    in: assets,
                    context: context
                )
            }
        }
        let configuration = context.temporaryDirectory.appendingPathComponent("PriConfig.xml")
        try FileSystem.write(Data(Self.resourceIndexConfiguration.utf8), to: configuration)
        try Subprocess.run(context.toolbox.path(of: .makepri), [
            "new",
            "/o",
            "/pr",
            Self.windowsPath(directory),
            "/cf",
            Self.windowsPath(configuration),
            "/in",
            options.msix?.identityName ?? profile.appID,
            "/of",
            Self.windowsPath(directory.appendingPathComponent("resources.pri")),
        ])
        context.report(.progress("Made the package's images"))
    }

    /// Makes `images` in `directory` from the image at `source` with one call to `magick`.
    private func makeImages(
        _ images: [PackageImage],
        from source: String,
        in directory: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        try Subprocess.run(
            context.toolbox.path(of: .magick),
            Self.imageArguments(images, from: source, in: directory)
        )
    }

    /// `magick`'s arguments to make `images` in `directory` from the image at `source`, which it reads once.
    static func imageArguments(_ images: [PackageImage], from source: String, in directory: String) -> [String] {
        var arguments = [source, "-background", "none", "-gravity", "center"]
        for image in images {
            arguments += [
                "(",
                "+clone",
                "-resize",
                "\(image.iconSize)x\(image.iconSize)",
                "-extent",
                "\(image.size)x\(image.size)",
                "-write",
                directory.appendingPathComponent(image.name),
                "+delete",
                ")",
            ]
        }
        return arguments + ["null:"]
    }

    /// `makepri`'s configuration: it indexes files by the qualifiers in their names, such as `scale-200`. That which
    /// `makepri createconfig` writes would also split the index into packages by language and scale.
    static let resourceIndexConfiguration = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <resources targetOsVersion="10.0.0" majorVersion="1">
      <index root="\\" startIndexAt="\\">
        <default>
          <qualifier name="Language" value="en-US"/>
          <qualifier name="Contrast" value="standard"/>
          <qualifier name="Scale" value="200"/>
          <qualifier name="HomeRegion" value="001"/>
          <qualifier name="TargetSize" value="256"/>
          <qualifier name="LayoutDirection" value="LTR"/>
          <qualifier name="DXFeatureLevel" value="DX9"/>
          <qualifier name="Configuration" value=""/>
          <qualifier name="AlternateForm" value=""/>
        </default>
        <indexer-config type="folder" foldernameAsQualifier="false" filenameAsQualifier="true" qualifierDelimiter="."/>
      </index>
    </resources>
    
    """

    // MARK: The manifest

    /// The newest version of Windows that packages say they were tested on, which only tells Windows not to give them
    /// the behaviour of earlier ones.
    static let testedSystemVersion = "10.0.26100.0"

    /// Generates `AppxManifest.xml`.
    ///
    /// - Parameters:
    ///   - msix: The package's options.
    ///   - executable: The executable's file name, with `.exe`.
    ///   - version: The package's version, as ``packageVersion(_:buildNumber:for:)`` gives it.
    ///   - architecture: The architecture of the package's binaries.
    /// - Returns: The manifest's XML.
    func packageManifest(
        _ msix: WindowsMSIXOptions,
        executable: String,
        version: String,
        architecture: WindowsArchitecture
    ) -> String {
        let name = XML.escape(profile.displayName)
        let description = XML.escape(msix.description ?? options.fileDescription ?? profile.displayName)
        let tested = [msix.minimumSystemVersion, Self.testedSystemVersion]
            .max { $0.compare($1, options: .numeric) == .orderedAscending } ?? Self.testedSystemVersion
        let visualCPlusPlus = copiesVisualCPlusPlusRuntime ? "" : """
        
            <PackageDependency Name="Microsoft.VCLibs.140.00.UWPDesktop" MinVersion="14.0.24217.0" \
        Publisher="CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US"/>
        """
        let extensions = manifestExtensions(executable: executable).map { "\n" + $0 }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- The manifest of the package, which sd-cli bundle wrote. -->
        <Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10" \
        xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10" \
        xmlns:uap3="http://schemas.microsoft.com/appx/manifest/uap/windows10/3" \
        xmlns:uap10="http://schemas.microsoft.com/appx/manifest/uap/windows10/10" \
        xmlns:com="http://schemas.microsoft.com/appx/manifest/com/windows10" \
        xmlns:desktop="http://schemas.microsoft.com/appx/manifest/desktop/windows10" \
        xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities" \
        IgnorableNamespaces="uap uap3 uap10 com desktop rescap">
          <Identity Name="\(XML.escape(msix.identityName ?? profile.appID))" \
        Publisher="\(XML.escape(msix.publisher))" Version="\(version)" \
        ProcessorArchitecture="\(architecture.windowsName)"/>
          <Properties>
            <DisplayName>\(name)</DisplayName>
            <PublisherDisplayName>\(XML.escape(msix.publisherDisplayName))</PublisherDisplayName>
            <Description>\(description)</Description>
            <Logo>Assets\\StoreLogo.png</Logo>
          </Properties>
          <Dependencies>
            <TargetDeviceFamily Name="Windows.Desktop" MinVersion="\(msix.minimumSystemVersion)" \
        MaxVersionTested="\(tested)"/>\(visualCPlusPlus)
          </Dependencies>
          <Resources>
            <Resource Language="en-US"/>
          </Resources>
          <Applications>
            <Application Id="App" Executable="\(XML.escape(executable))" \
        uap10:RuntimeBehavior="packagedClassicApp" uap10:TrustLevel="mediumIL">
              <uap:VisualElements DisplayName="\(name)" Description="\(description)" BackgroundColor="transparent" \
        Square150x150Logo="Assets\\Square150x150Logo.png" Square44x44Logo="Assets\\Square44x44Logo.png"/>
              <Extensions>\(extensions)
              </Extensions>
            </Application>
          </Applications>
          <Capabilities>
            <rescap:Capability Name="runFullTrust"/>
          </Capabilities>
        </Package>
        
        """
    }

    /// The extensions of the manifest: the URL schemes, the document types, and the COM class that Windows calls for a
    /// click on a notification, starting `executable` if it isn't running.
    private func manifestExtensions(executable: String) -> [String] {
        let name = XML.escape(profile.displayName)
        var extensions = profile.urlSchemes.map { scheme in
            """
                    <uap3:Extension Category="windows.protocol">
                      <uap3:Protocol Name="\(XML.escape(scheme.lowercased()))" Parameters="&quot;%1&quot;"/>
                    </uap3:Extension>
            """
        }
        for (index, type) in profile.documentTypes.enumerated() {
            let mimeType = type.mimeType.map { " ContentType=\"\(XML.escape($0.lowercased()))\"" } ?? ""
            let logo = type.icons.windowsFile == nil ? "" : """
            
                        <uap:Logo>Assets\\\(Self.documentImageName(index)).png</uap:Logo>
            """
            let fileTypes = type.extensions.map { fileExtension in
                """
                
                              <uap:FileType\(mimeType)>.\(XML.escape(fileExtension.lowercased()))</uap:FileType>
                """
            }
            extensions.append("""
                    <uap3:Extension Category="windows.fileTypeAssociation">
                      <uap3:FileTypeAssociation Name="\(Self.associationName(of: type))" Parameters="&quot;%1&quot;">
                        <uap:DisplayName>\(XML.escape(type.name))</uap:DisplayName>\(logo)
                        <uap:SupportedFileTypes>\(fileTypes.joined())
                        </uap:SupportedFileTypes>
                      </uap3:FileTypeAssociation>
                    </uap3:Extension>
            """)
        }
        let classID = ToastActivator.classID(applicationID: profile.appID)
        extensions.append("""
                <com:Extension Category="windows.comServer">
                  <com:ComServer>
                    <com:ExeServer Executable="\(XML.escape(executable))" \
        Arguments="\(ToastActivator.launchOption)" DisplayName="\(name)">
                      <com:Class Id="\(classID)" DisplayName="\(name)"/>
                    </com:ExeServer>
                  </com:ComServer>
                </com:Extension>
                <desktop:Extension Category="windows.toastNotificationActivation">
                  <desktop:ToastNotificationActivation ToastActivatorCLSID="\(classID)"/>
                </desktop:Extension>
        """)
        return extensions
    }

    /// The name of the association of the documents of `type`, which people don't see: its first extension or, if that
    /// has characters that a manifest doesn't allow in the name, a digest of it.
    static func associationName(of type: DocumentType) -> String {
        let first = (type.extensions.first ?? "").lowercased()
        let isAllowed = first.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return isAllowed ? first : "type-" + Digest.hex(Digest.fnv1a(first, seed: 0)).lowercased()
    }
}

// MARK: - IconFile

/// Reads the directory of an `.ico` file.
enum IconFile {
    /// Returns the position in the file of its largest image, by width and then by bits per pixel.
    ///
    /// - Parameter bytes: The file's bytes.
    /// - Returns: The position, counted from zero.
    /// - Throws: ``BundlerError`` if the file has no images or is cut short.
    static func largestImage(in bytes: [UInt8]) throws(BundlerError) -> Int {
        let reader = ByteReader(bytes: bytes, description: "the icon's images")
        let count = try Int(reader.uint16(at: 4))
        guard try reader.uint32(at: 0) == 0x0001_0000, count > 0 else {
            throw BundlerError("a WindowsIcon isn't an .ico file with images")
        }
        var largest = (position: 0, width: 0, depth: 0)
        for position in 0 ..< count {
            let entry = 6 + position * 16
            // A width of 256 doesn't fit in the byte, and is written as 0.
            let byte = try Int(reader.bytes(entry ..< entry + 1)[0])
            let width = byte == 0 ? 256 : byte
            let depth = try Int(reader.uint16(at: entry + 6))
            if (width, depth) > (largest.width, largest.depth) {
                largest = (position, width, depth)
            }
        }
        return largest.position
    }
}
