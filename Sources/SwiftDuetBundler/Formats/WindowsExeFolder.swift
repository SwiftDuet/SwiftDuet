import Foundation
import PathWorks

// MARK: - WindowsExeFolder

/// Implements the `WindowsExeFolder` format: a flat folder containing the executable, bundled DLLs, resources, and
/// licences (written directly into the output directory alongside unrelated existing files).
///
/// ```text
/// <output directory>/
///     <ExecutableName>.exe
///     <imported build DLLs, plus Swift runtime DLLs when Packaging is copy>
///     <package>_<target>.bundle…
///     Licenses/
/// ```
///
/// The executable is stamped post-build with its icon and its documents', version resource, manifest (via `rc.exe` and
/// Win32 `UpdateResourceW`), and GUI subsystem flag so no console window opens; this happens post-build because
/// `swift build` linker flags apply to build DLLs as well. Windows finds DLLs beside the executable first, and
/// `Bundle.module` finds resource bundles beside `Bundle.main`.
///
/// When `Packaging: static`, Swift runtime libraries are linked statically into binaries (which then import only Visual
/// C++ runtime DLLs). Debug builds cannot statically link Foundation without clashing with `SwiftOnoneSupport`, so
/// static debug builds fall back to `wrappe` with a warning. When packed with `wrappe`, the folder packs into a single
/// self-extracting executable targeting local app data, leaving only `Licenses` beside it. Visual C++ runtime DLLs are
/// bundled only when `AddVisualC++Runtime: true` and `Packaging` is not `system`; otherwise the host must install
/// Microsoft's Visual C++ Redistributable.
///
/// With `Signature`, `signtool` signs the executable and the DLLs that have no signature yet after the executable is
/// stamped, before `wrappe` packs them, and then the packed executable, whose runner finds its payload by searching
/// back for its marker, past the certificate table.
///
/// With several `Architectures`, there is one folder for each, in a directory of its own inside the output directory,
/// or one archive for each, with the architecture in its name (see ``parts``). With `MSIX`, the output directory gets a
/// package of the folder, or a bundle of the packages of all of them, instead.
struct WindowsExeFolder: DistributableFormat {
    /// Bundler profile.
    let profile: Profile
    /// Format options.
    let options: WindowsExeFolderOptions
    /// Directory containing the configuration file, used to resolve relative profile paths.
    let configurationDirectory: String
    /// Architecture that the folder is built for, or `nil` to build for the toolchain's without naming it.
    var architecture: WindowsArchitecture?

    /// Standard Windows icon image sizes in pixels.
    static let iconSizes = [256, 128, 64, 48, 32, 16]

    /// Resource language ID (English - United States) with Unicode code page `1200` for version strings.
    static let resourceLanguage = 0x0409

    /// External CLI tools required (`llvm-objdump`, `rc`, `magick` when converting the PNG of an `Icon`, `wrappe` when
    /// packed, and `signtool` when signed).
    var requiredTools: [Tool] {
        var tools: [Tool] = [.objdump, .rc]
        let convertsIcon = options.ico == nil && profile.icon != nil
        let convertsDocumentIcons = profile.documentTypes.contains { $0.icons.windowsFile?.isPNG == true }
        if convertsIcon || convertsDocumentIcons || options.msix != nil {
            tools.append(.magick)
        }
        if options.msix != nil {
            tools += [.makeappx, .makepri]
        }
        if isPacked {
            tools.append(.wrappe)
        }
        if options.signature != nil {
            tools.append(.signtool)
        }
        return tools
    }

    /// One folder for each of the profile's `Architectures`, or this one if it names none.
    var parts: [any DistributableFormat] {
        guard !options.architectures.isEmpty else {
            return [self]
        }
        return options.architectures.map { architecture in
            var part = self
            part.architecture = architecture
            return part
        }
    }

    /// The architecture, when there are other folders for the others, and so its files need a place of their own.
    private var distinguishingArchitecture: WindowsArchitecture? {
        options.architectures.count > 1 ? architecture : nil
    }

    /// Whether Swift's runtime links statically (`Packaging: static` in release builds).
    var linksStatically: Bool {
        options.packaging == .static && profile.configuration == .release
    }

    /// Whether the folder is packed with `wrappe` (`Packaging: wrappe`, or `Packaging: static` in debug builds).
    var isPacked: Bool {
        options.packaging == .wrappe || (options.packaging == .static && profile.configuration == .debug)
    }

    /// Warnings emitted when `Packaging: static` falls back to `wrappe` in debug builds, and when a package needs
    /// another.
    var warnings: [String] {
        guard options.packaging == .static, profile.configuration == .debug else {
            return packageWarnings
        }
        return ["""
        \(profile.name) has Packaging: static, which can't link Swift's runtime statically into a debug build on \
        Windows, whose static Foundation clashes with SwiftOnoneSupport: its folder is packed with wrappe instead, as \
        Packaging: wrappe does
        """]
    }

    /// Chooses the architecture, and links Swift's runtime statically when asked (executable metadata and subsystem
    /// flags are applied post-build so `swift build` flags do not leak into build DLLs).
    var buildArguments: [String] {
        (architecture ?? .host).buildArguments(linksStatically: linksStatically)
    }

    /// Profile-referenced input files (the `.ico` or PNG icons, and the signature's PFX, or Artifact Signing's metadata
    /// and dlib) that must exist before building.
    var namedFiles: [(key: String, path: String)] {
        let format = FormatKey.windowsExeFolder.rawValue
        var files: [(key: String, path: String)] = if let ico = options.ico {
            [("\(format).Ico", ico)]
        }
        else {
            []
        }
        // A package's images come from Icon, even if the executable's icon is another.
        if let icon = profile.icon, options.ico == nil || options.msix != nil {
            files.append(("Icon", icon))
        }
        for (index, type) in profile.documentTypes.enumerated() {
            if let file = type.icons.windowsFile {
                files.append(("DocumentTypes[\(index)].\(file.key)", file.path))
            }
        }
        switch options.signature?.certificate {
        case let .file(file, _):
            files.append(("\(format).Signature.File", file))
        case let .artifactSigning(metadata, dlib):
            files.append(("\(format).Signature.ArtifactSigning.Metadata", metadata))
            files.append(("\(format).Signature.ArtifactSigning.Dlib", dlib))
        case .thumbprint, .subject, nil:
            break
        }
        return files + licenceFiles
    }

    /// Marker `.exe` file name indicating an existing installation in `output`, which a package isn't.
    func outputMarker(for product: PackageGraph.Product) -> String? {
        options.msix == nil ? executableName(of: product) + ".exe" : nil
    }

    /// Optional `.zip` archive wrapper (`Compress-Archive`), or `nil` if unarchived. Its name has the architecture when
    /// there are several.
    var archive: Archive? {
        guard var zipArchive = options.zipArchive else {
            return nil
        }
        if let distinguishingArchitecture {
            zipArchive.fileName = distinguishingArchitecture.naming(zipArchive.fileName)
        }
        return .compressArchive(zipArchive)
    }

    /// The output directory, or, when there are several architectures, the directory in it called as this one.
    func directory(in output: String) -> String {
        distinguishingArchitecture.map { output.appendingPathComponent($0.rawValue) } ?? output
    }

    /// Folder output path (directly in `output`).
    func destination(in output: String) -> String {
        output
    }

    /// Validates that version numbers and build number fit in Windows 16-bit version fields (`<= 65535`), that the
    /// profile's values can go in the manifest of an MSIX package, if it makes one, and that the PC has what the
    /// architectures other than its own need.
    ///
    /// - Parameters:
    ///   - toolbox: Resolved CLI tools.
    ///   - version: Expanded application version.
    /// - Throws: ``BundlerError`` if any component exceeds 65535, if a value can't go in a package, if `wrappe` would
    ///   pack for another architecture, or if the DLLs to copy for another architecture aren't on the PC.
    func checkBeforeBuilding(toolbox: Toolbox, version: AppVersion) throws(BundlerError) {
        _ = try Self.fileVersion(version, buildNumber: profile.buildNumber)
        try checkPackageValues(version: version)
        for architecture in options.architectures where architecture.isCrossCompiled {
            let key = "\(profile.name).\(FormatKey.windowsExeFolder.rawValue)"
            guard !isPacked else {
                throw BundlerError("""
                \(key).Architectures has \(architecture.rawValue), which wrappe can't pack for on this PC: its runner \
                is \(WindowsArchitecture.host.rawValue). Use Packaging: copy
                """)
            }
            let module = SwiftToolchain.runtimeModule(for: architecture, swift: toolbox.path(of: .swift))
            guard options.packaging != .copy || FileSystem.exists(module) else {
                throw BundlerError("""
                \(key).Architectures has \(architecture.rawValue), whose Swift DLLs aren't on this PC, in \(module): \
                add its redistributable with Swift's installer, or use Packaging: static
                """)
            }
            guard !copiesVisualCPlusPlusRuntime || VisualStudio.runtimeDirectory(for: architecture) != nil else {
                throw BundlerError("""
                \(key).AddVisualC++Runtime needs the Visual C++ runtime for \(architecture.rawValue), which comes with \
                Visual Studio's MSVC build tools for it: add them with Visual Studio's installer
                """)
            }
        }
    }

    /// Whether the Visual C++ runtime's DLLs go beside the executable.
    var copiesVisualCPlusPlusRuntime: Bool {
        options.addsVisualCPlusPlusRuntime && options.packaging.copiesSwiftLibraries
    }

    /// Base executable file name inside the folder (without `.exe`).
    func executableName(of product: PackageGraph.Product) -> String {
        options.executableName ?? product.name
    }

    /// Assembles the Windows distribution folder at `destination`.
    ///
    /// - Parameters:
    ///   - context: Build outputs and package metadata.
    ///   - destination: Target directory (conflicting files are overwritten).
    /// - Throws: ``BundlerError`` if copying, resource embedding, or tool invocation fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError) {
        let folder = isPacked ? context.temporaryDirectory.appendingPathComponent("Folder") : destination
        try FileSystem.createDirectory(folder)

        let executableBase = executableName(of: context.product)
        let executableName = executableBase + ".exe"
        let executable = folder.appendingPathComponent(executableName)
        let built = context.binDirectory.appendingPathComponent(context.product.name + ".exe")
        try FileSystem.copy(built, to: executable)
        try giveIdentity(to: executable, context: context)
        let copiedDLLs = try copyDLLs(of: executable, to: folder, context: context)
        if let architecture {
            for name in [executableName] + copiedDLLs.map(\.name) {
                try PortableExecutable.check(folder.appendingPathComponent(name), isFor: architecture)
            }
        }
        try copyDebugSymbols(
            executableBase: executableBase,
            buildDLLs: copiedDLLs.filter { $0.origin == .build }.map(\.name),
            context: context
        )
        try context.copyResourceBundles(to: folder)
        if let signature = options.signature {
            // Signed before wrappe packs them, because they run from where it unpacks them.
            try sign(
                [executable] + copiedDLLs.map { folder.appendingPathComponent($0.name) },
                with: signature,
                context: context
            )
        }

        if isPacked {
            let packed = destination.appendingPathComponent(executableName)
            try Wrappe.pack(
                folder,
                command: executableName,
                into: packed,
                appID: profile.appID,
                buildNumber: profile.buildNumber,
                compressionLevel: options.wrappeCompressionLevel,
                context: context
            )
            if let signature = options.signature {
                try sign([packed], with: signature, context: context)
            }
        }
        try copyLicences(
            for: .windows,
            to: destination.appendingPathComponent("Licenses"),
            context: context,
            packsWithWrappe: isPacked
        )
    }

    // MARK: The executable's identity

    /// Embeds the icons, version info, and manifest into `executable`, and switches to the Windows GUI subsystem unless
    /// `options.console` is set.
    private func giveIdentity(to executable: String, context: AssemblyContext) throws(BundlerError) {
        let directory = context.temporaryDirectory.appendingPathComponent("Resources")
        try FileSystem.createDirectory(directory)

        var icon: String?
        if let ico = options.ico {
            icon = resolve(ico)
        }
        else if let png = profile.icon {
            icon = try makeIco("Icon.ico", from: png, in: directory, context: context)
        }
        var documentIcons: [(number: Int, path: String)] = []
        for (type, number) in zip(profile.documentTypes, DocumentType.iconIDs(of: profile.documentTypes)) {
            guard let number, let file = type.icons.windowsFile else {
                continue
            }
            let ico = file.isPNG
                ? try makeIco("Document-\(number).ico", from: file.path, in: directory, context: context)
                : resolve(file.path)
            documentIcons.append((number, ico))
        }

        let manifest = directory.appendingPathComponent("Application.manifest")
        try FileSystem.write(Data(Self.manifest(dpiAwareness: options.dpiAwareness).utf8), to: manifest)
        let script = directory.appendingPathComponent("Resources.rc")
        let text = try Self.resourceScript(
            profile: profile,
            options: options,
            version: context.version,
            originalFilename: executable.fileName,
            icon: icon,
            documentIcons: documentIcons,
            manifest: manifest
        )
        try FileSystem.write(Data(text.utf8), to: script)
        let compiled = directory.appendingPathComponent("Resources.res")
        try Subprocess.run(context.toolbox.path(of: .rc), ["/nologo", "/fo", compiled, script])

        let entries = try ResourceFile.entries(in: FileSystem.read(compiled))
        try ExecutableResources.update(executable, with: entries)
        var described = ["the version information", "the manifest"]
        if !documentIcons.isEmpty {
            described.insert("its documents' icons", at: 0)
        }
        if icon != nil {
            described.insert("the icon", at: 0)
        }
        if !options.console {
            let bytes = try PortableExecutable.settingGraphicalSubsystem(of: FileSystem.read(executable))
            try FileSystem.write(Data(bytes), to: executable)
            described.append("the graphical subsystem")
        }
        let list = described.dropLast().joined(separator: ", ") + " and " + (described.last ?? "")
        context.report(.progress("Gave \(executable.fileName) \(list)"))
    }

    /// Converts the PNG at `png`, relative to the configuration file, with `magick` into the file `name` of
    /// `directory`, with ``iconSizes``, and returns its path.
    private func makeIco(
        _ name: String,
        from png: String,
        in directory: String,
        context: AssemblyContext
    ) throws(BundlerError) -> String {
        let ico = directory.appendingPathComponent(name)
        try Subprocess.run(context.toolbox.path(of: .magick), [
            resolve(png),
            "-background",
            "none",
            "-define",
            "icon:auto-resize=" + Self.iconSizes.map(String.init).joined(separator: ","),
            ico,
        ])
        context.report(.progress("Made \(name) from \(png.fileName)"))
        return ico
    }

    /// Returns the four 16-bit version components (`major`, `minor`, `patch`, and `buildNumber ?? 0`).
    ///
    /// - Parameters:
    ///   - version: Expanded application version.
    ///   - buildNumber: Optional profile build number.
    /// - Returns: Four numeric version components.
    /// - Throws: ``BundlerError`` if any component exceeds `65535`.
    static func fileVersion(_ version: AppVersion, buildNumber: Int?) throws(BundlerError) -> [Int] {
        let numbers = version.numeric.split(separator: ".").compactMap { Int($0) } + [buildNumber ?? 0]
        guard numbers.allSatisfy({ $0 <= 65535 }) else {
            throw BundlerError("""
            the version, \(version.numeric), and BuildNumber, \(buildNumber ?? 0), must be numbers of 65535 or less on \
            Windows, whose executables hold four numbers of 16 bits
            """)
        }
        return numbers
    }

    /// Generates the UTF-8 `.rc` resource script embedding the icons, manifest, and version metadata.
    ///
    /// Uses ``fileVersion(_:buildNumber:)`` for numeric versions and maps string metadata (`ProductVersion`,
    /// `ProductName`, `FileDescription`, optional `CompanyName`, optional `LegalCopyright`, and `OriginalFilename`).
    ///
    /// - Parameters:
    ///   - profile: Active profile.
    ///   - options: Format options.
    ///   - version: Expanded application version.
    ///   - originalFilename: Executable file name including `.exe`.
    ///   - icon: Absolute path to `.ico` file, or `nil`.
    ///   - documentIcons: Absolute paths to the `.ico` files of the profile's `DocumentTypes`, with their numbers.
    ///   - manifest: Absolute path to application manifest file.
    /// - Returns: `.rc` script source text.
    /// - Throws: ``BundlerError`` if any version component exceeds `65535`.
    static func resourceScript(
        profile: Profile,
        options: WindowsExeFolderOptions,
        version: AppVersion,
        originalFilename: String,
        icon: String?,
        documentIcons: [(number: Int, path: String)] = [],
        manifest: String
    ) throws(BundlerError) -> String {
        let numbers = try fileVersion(version, buildNumber: profile.buildNumber)
        let commas = numbers.map(String.init).joined(separator: ",")
        var strings: [(String, String)] = []
        if let company = options.companyName {
            strings.append(("CompanyName", company))
        }
        strings.append(("FileDescription", options.fileDescription ?? profile.displayName))
        strings.append(("FileVersion", numbers.map(String.init).joined(separator: ".")))
        strings.append(("InternalName", String(originalFilename.dropLast(4))))
        if let copyright = profile.copyright {
            strings.append(("LegalCopyright", copyright))
        }
        strings.append(("OriginalFilename", originalFilename))
        strings.append(("ProductName", profile.displayName))
        strings.append(("ProductVersion", version.text))

        var lines = [
            "// The resources of \(originalFilename), which sd-cli bundle wrote.",
            "#pragma code_page(65001)",
            "LANGUAGE 0x09, 0x01",
        ]
        if let icon {
            lines.append("1 ICON \(quoted(icon))")
        }
        lines += documentIcons.map { "\($0.number) ICON \(quoted($0.path))" }
        lines += [
            "1 24 \(quoted(manifest))",
            "1 VERSIONINFO",
            "FILEVERSION \(commas)",
            "PRODUCTVERSION \(commas)",
            "FILEFLAGSMASK 0x3F",
            "FILEFLAGS 0x0",
            "FILEOS 0x40004",
            "FILETYPE 0x1",
            "FILESUBTYPE 0x0",
            "BEGIN",
            "    BLOCK \"StringFileInfo\"",
            "    BEGIN",
            "        BLOCK \"040904B0\"",
            "        BEGIN",
        ]
        lines += strings.map { "            VALUE \(quoted($0.0)), \(quoted($0.1))" }
        lines += [
            "        END",
            "    END",
            "    BLOCK \"VarFileInfo\"",
            "    BEGIN",
            "        VALUE \"Translation\", 0x409, 1200",
            "    END",
            "END",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// Escapes `text` as a double-quoted `.rc` string literal (`""` for quotes, `\\` for backslashes, and control
    /// escapes).
    static func quoted(_ text: String) -> String {
        var result = "\""
        for character in text {
            switch character {
            case "\"": result += "\"\""
            case "\\": result += #"\\"#
            case "\n": result += #"\n"#
            case "\r": result += #"\r"#
            case "\t": result += #"\t"#
            default: result.append(character)
            }
        }
        return result + "\""
    }

    /// Generates the embedded Win32 application manifest XML (DPI awareness, Windows 10/11 compatibility, Common
    /// Controls v6 visual styles, and `asInvoker` execution level).
    ///
    /// - Parameter dpiAwareness: Configured DPI awareness level.
    /// - Returns: Manifest XML string.
    static func manifest(dpiAwareness: WindowsExeFolderOptions.DPIAwareness) -> String {
        let (dpiAware, awareness) = switch dpiAwareness {
        case .unaware: ("false", "unaware")
        case .system: ("true", "system")
        case .perMonitor: ("true/pm", "PerMonitor")
        case .perMonitorV2: ("true/pm", "PerMonitorV2, PerMonitor")
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <!-- The manifest of the executable, which sd-cli bundle wrote. -->
        <assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
          <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
            <security>
              <requestedPrivileges>
                <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
              </requestedPrivileges>
            </security>
          </trustInfo>
          <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
            <application>
              <!-- Windows 10 and Windows 11 -->
              <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
            </application>
          </compatibility>
          <application xmlns="urn:schemas-microsoft-com:asm.v3">
            <windowsSettings>
              <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">\(dpiAware)</dpiAware>
              <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">\(awareness)</dpiAwareness>
            </windowsSettings>
          </application>
          <dependency>
            <dependentAssembly>
              <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" \
        processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
            </dependentAssembly>
          </dependency>
        </assembly>
        
        """
    }

    // MARK: Signature

    /// Signs those of `binaries` that have no signature yet with one call to `signtool`; those that have one, such as
    /// the Visual C++ runtime's DLLs, which Microsoft signs, keep it.
    ///
    /// - Parameters:
    ///   - binaries: Absolute paths of the executables and DLLs to sign.
    ///   - signature: The profile's signature.
    ///   - context: Assembly context providing tools and progress reporting.
    /// - Throws: ``BundlerError`` if reading a binary fails, or `signtool` fails or warns.
    private func sign(
        _ binaries: [String],
        with signature: WindowsExeFolderOptions.Signature,
        context: AssemblyContext
    ) throws(BundlerError) {
        var unsigned: [String] = []
        var alreadySigned: [String] = []
        for binary in binaries {
            if try PortableExecutable.hasSignature(FileSystem.read(binary)) {
                alreadySigned.append(binary.fileName)
            }
            else {
                unsigned.append(binary)
            }
        }
        if !alreadySigned.isEmpty {
            context.report(.progress("Left the signatures of \(alreadySigned.joined(separator: ", ")) as they are"))
        }
        guard !unsigned.isEmpty else {
            return
        }
        try runSigntool(on: unsigned, with: signature, context: context)
    }

    /// Signs `files` with one call to `signtool`.
    ///
    /// - Parameters:
    ///   - files: Absolute paths of the executables, DLLs or package to sign.
    ///   - signature: The profile's signature.
    ///   - context: Assembly context providing tools and progress reporting.
    /// - Throws: ``BundlerError`` if `signtool` fails or warns.
    func runSigntool(
        on files: [String],
        with signature: WindowsExeFolderOptions.Signature,
        context: AssemblyContext
    ) throws(BundlerError) {
        var secrets: [String] = []
        if case let .file(_, password?) = signature.certificate {
            secrets.append(password)
        }
        try Subprocess.run(
            context.toolbox.path(of: .signtool),
            signingArguments(signature) + files.map(Self.windowsPath),
            hiding: secrets
        )
        let names = files.map(\.fileName).joined(separator: ", ")
        let timestamp = signature.timestampServer.map { ", timestamped by \($0)" } ?? ", without a timestamp"
        context.report(.progress("Signed \(names) with \(Self.describe(signature.certificate))\(timestamp)"))
    }

    /// `signtool`'s arguments before the files: `sign` with SHA-256, the certificate, and the RFC 3161 timestamp.
    ///
    /// - Parameter signature: The profile's signature.
    /// - Returns: The arguments.
    func signingArguments(_ signature: WindowsExeFolderOptions.Signature) -> [String] {
        var arguments = ["sign", "/fd", "SHA256"]
        switch signature.certificate {
        case let .thumbprint(thumbprint, machineStore):
            arguments += ["/sha1", thumbprint] + (machineStore ? ["/sm"] : [])
        case let .subject(subject, machineStore):
            arguments += ["/n", subject] + (machineStore ? ["/sm"] : [])
        case let .file(file, password):
            arguments += ["/f", Self.windowsPath(resolve(file))] + (password.map { ["/p", $0] } ?? [])
        case let .artifactSigning(metadata, dlib):
            arguments += ["/dlib", Self.windowsPath(resolve(dlib)), "/dmdf", Self.windowsPath(resolve(metadata))]
        }
        if let server = signature.timestampServer {
            arguments += ["/tr", server, "/td", "SHA256"]
        }
        return arguments
    }

    /// A path with Windows's separators, so that `signtool` never takes one for an option.
    static func windowsPath(_ path: String) -> String {
        path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Names a certificate in a progress message.
    private static func describe(_ certificate: WindowsExeFolderOptions.Signature.Certificate) -> String {
        switch certificate {
        case let .thumbprint(thumbprint, _): "the certificate \(thumbprint)"
        case let .subject(subject, _): "the certificate of \(subject)"
        case let .file(file, _): file.fileName
        case .artifactSigning: "Artifact Signing"
        }
    }

    // MARK: DLLs

    /// Classification of where an imported DLL resides.
    enum DLLOrigin: Equatable {
        /// Produced by the Swift build.
        case build
        /// Shipped in the Swift toolchain runtime directory.
        case swift
        /// Windows system directory or virtual API set resolved by the OS.
        case system
        /// Microsoft Visual C++ Redistributable runtime DLL.
        case visualCPlusPlusRuntime
    }

    /// Imported DLL resolved to an origin and optional disk path.
    struct LocatedDLL: Equatable {
        /// DLL file name, such as `swiftCore.dll`.
        let name: String
        /// Absolute file path, or empty string for OS API sets or unlocated Visual C++ runtime DLLs.
        let path: String
        /// Resolved origin classification.
        let origin: DLLOrigin
    }

    /// Copies build-produced DLLs (plus Swift runtime DLLs unless using system runtime, and Visual C++ runtime DLLs
    /// when requested) into `folder` beside `executable`, returning the copied DLLs.
    @discardableResult
    private func copyDLLs(
        of executable: String,
        to folder: String,
        context: AssemblyContext
    ) throws(BundlerError) -> [LocatedDLL] {
        let objdump = context.toolbox.path(of: .objdump)
        let runtimeDirectories = try runtimeDirectories(context: context)
        let visualCPlusPlusDirectory = architecture.flatMap {
            $0.isCrossCompiled ? VisualStudio.runtimeDirectory(for: $0) : nil
        }
        let systemDirectory = Paths.absolute(Toolbox.environmentVariable("SystemRoot") ?? "C:/Windows")
            .appendingPathComponent("System32")
        let selection = try Self.selectDLLs(
            importedBy: executable,
            copiesSwiftLibraries: options.packaging.copiesSwiftLibraries,
            copiesVisualCPlusPlusRuntime: options.addsVisualCPlusPlusRuntime,
            imports: { path throws(BundlerError) in
                try Self.importedDLLs(inObjdumpOutput: Subprocess.run(objdump, ["-p", path]))
            },
            locate: { name in
                Self.locate(
                    name,
                    binDirectory: context.binDirectory,
                    runtimeDirectories: runtimeDirectories,
                    visualCPlusPlusDirectory: visualCPlusPlusDirectory,
                    systemDirectory: systemDirectory
                )
            }
        )
        for name in selection.missing {
            context.report(.warning("""
            \(executable.fileName) imports \(name), which isn't in the build, the toolchain or \
            the system's directory, and must come with the system
            """))
        }
        for dll in selection.copied {
            try FileSystem.copy(dll.path, to: folder.appendingPathComponent(dll.name))
        }
        if !selection.copied.isEmpty {
            context.report(.progress("Copied the DLLs: \(selection.copied.map(\.name).joined(separator: ", "))"))
        }
        if !selection.visualCPlusPlusRuntime.isEmpty {
            context.report(.progress("""
            Left out the Visual C++ runtime's DLLs, which the system must have from Microsoft's Visual C++ \
            Redistributable: \(selection.visualCPlusPlusRuntime.joined(separator: ", "))
            """))
        }
        return selection.copied
    }

    /// Directories with Swift's runtime DLLs: the toolchain's, or, for another architecture, one with those extracted
    /// from Swift's merge module, unless they're linked statically or the PC doesn't have it.
    private func runtimeDirectories(context: AssemblyContext) throws(BundlerError) -> [String] {
        let swift = context.toolbox.path(of: .swift)
        guard let architecture, architecture.isCrossCompiled else {
            return try SwiftToolchain.runtimeLibraryPaths(swift: swift)
        }
        let module = SwiftToolchain.runtimeModule(for: architecture, swift: swift)
        guard !linksStatically, FileSystem.exists(module) else {
            return []
        }
        let directory = context.temporaryDirectory.appendingPathComponent("SwiftRuntime")
        try MergeModule.extract(module, to: directory, temporaryDirectory: context.temporaryDirectory)
        context.report(.progress("Took Swift's DLLs for \(architecture.rawValue) from \(module.fileName)"))
        return [directory]
    }

    /// Copies `.pdb` symbol files from `context.binDirectory` into `context.outputDirectory` when
    /// `DebugSymbols: separate` is configured.
    private func copyDebugSymbols(
        executableBase: String,
        buildDLLs: [String],
        context: AssemblyContext
    ) throws(BundlerError) {
        guard profile.build.debugSymbols == .separate else {
            return
        }
        try FileSystem.createDirectory(context.outputDirectory)
        let executablePDB = context.binDirectory.appendingPathComponent(context.product.name + ".pdb")
        var copied: [String] = []
        if FileSystem.exists(executablePDB) {
            let targetName = executableBase + ".pdb"
            try FileSystem.copy(executablePDB, to: context.outputDirectory.appendingPathComponent(targetName))
            copied.append(targetName)
        }
        else {
            context.report(.warning("""
            DebugSymbols: separate expected \(executablePDB), which the build didn't produce
            """))
        }
        for dll in buildDLLs {
            let base = dll.separateExtension.base
            let pdb = context.binDirectory.appendingPathComponent(base + ".pdb")
            if FileSystem.exists(pdb) {
                let targetName = base + ".pdb"
                try FileSystem.copy(pdb, to: context.outputDirectory.appendingPathComponent(targetName))
                copied.append(targetName)
            }
        }
        if !copied.isEmpty {
            context.report(.progress("Copied the debug symbols: \(copied.joined(separator: ", "))"))
        }
    }

    /// Parses deduplicated imported and delay-loaded DLL names from `llvm-objdump -p` output in encounter order.
    ///
    /// - Parameter output: Raw output from `llvm-objdump -p`.
    /// - Returns: Imported DLL file names.
    static func importedDLLs(inObjdumpOutput output: String) -> [String] {
        var names: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingWhitespace()
            guard text.hasPrefix("DLL Name:") else {
                continue
            }
            let name = text.dropFirst("DLL Name:".count).trimmingWhitespace()
            if !name.isEmpty, !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                names.append(name)
            }
        }
        return names
    }

    /// Searches build, toolchain runtime, and `System32` directories in order for DLL `name`.
    ///
    /// API sets (`api-ms-*`, `ext-ms-*`) classify as `.system`; Visual C++ runtime DLLs classify as
    /// `.visualCPlusPlusRuntime` regardless of location (with an empty path if missing from disk).
    ///
    /// - Parameters:
    ///   - name: DLL file name.
    ///   - binDirectory: The build's products.
    ///   - runtimeDirectories: Swift's DLLs.
    ///   - visualCPlusPlusDirectory: The Visual C++ runtime's DLLs for another architecture, which are taken from there
    ///     instead of from `systemDirectory`, which has the PC's, or `nil` when building for the PC's.
    ///   - systemDirectory: `System32`.
    /// - Returns: Located DLL info, or `nil` if unresolved.
    static func locate(
        _ name: String,
        binDirectory: String,
        runtimeDirectories: [String],
        visualCPlusPlusDirectory: String? = nil,
        systemDirectory: String
    ) -> LocatedDLL? {
        let lowercased = name.lowercased()
        if lowercased.hasPrefix("api-ms-") || lowercased.hasPrefix("ext-ms-") {
            return LocatedDLL(name: name, path: "", origin: .system)
        }
        let isRuntime = isVisualCPlusPlusRuntime(name)
        let candidates = [(binDirectory, DLLOrigin.build)] + runtimeDirectories.map { ($0, .swift) }
            + [(isRuntime ? visualCPlusPlusDirectory ?? systemDirectory : systemDirectory, .system)]
        for (directory, origin) in candidates {
            let path = directory.appendingPathComponent(name)
            if FileSystem.exists(path) {
                return LocatedDLL(name: name, path: path, origin: isRuntime ? .visualCPlusPlusRuntime : origin)
            }
        }
        return isRuntime ? LocatedDLL(name: name, path: "", origin: .visualCPlusPlusRuntime) : nil
    }

    /// Returns whether `name` identifies a Microsoft Visual C++ Redistributable DLL (such as `vcruntime140.dll`,
    /// `msvcp140_1.dll`, or `ucrtbase.dll`).
    static func isVisualCPlusPlusRuntime(_ name: String) -> Bool {
        let lowercased = name.lowercased()
        guard lowercased.hasSuffix(".dll") else {
            return false
        }
        let stem = lowercased.dropLast(".dll".count)
        if stem == "ucrtbase" || stem == "ucrtbased" {
            return true
        }
        for prefix in ["vcruntime", "msvcp", "concrt", "vccorlib", "vcomp", "vcamp", "mfcm", "mfc"]
            where stem.hasPrefix(prefix) {
            if let first = stem.dropFirst(prefix.count).first, first.isASCII, first.isNumber {
                return true
            }
        }
        return false
    }

    /// Walks the transitive DLL dependency graph starting from `executable`, partitioning DLLs into copied, missing,
    /// and omitted Visual C++ runtime entries.
    ///
    /// Always copies build DLLs and (when `copiesSwiftLibraries` is `true`) toolchain runtime DLLs, recursing into
    /// their imports. Leaves system DLLs in place and omits Visual C++ runtime DLLs unless both `copiesSwiftLibraries`
    /// and
    /// `copiesVisualCPlusPlusRuntime` are `true`.
    ///
    /// - Parameters:
    ///   - executable: Path to the executable binary.
    ///   - copiesSwiftLibraries: Whether to copy Swift toolchain runtime DLLs.
    ///   - copiesVisualCPlusPlusRuntime: Whether to copy Visual C++ runtime DLLs alongside Swift runtime DLLs.
    ///   - imports: Closure returning DLLs imported by a binary.
    ///   - locate: Closure resolving a DLL name to disk location and origin.
    /// - Returns: Deduplicated DLLs to copy, missing required DLL names, and omitted Visual C++ runtime DLL names.
    /// - Throws: Errors propagated from `imports`.
    static func selectDLLs(
        importedBy executable: String,
        copiesSwiftLibraries: Bool,
        copiesVisualCPlusPlusRuntime: Bool,
        imports: (String) throws(BundlerError) -> [String],
        locate: (String) -> LocatedDLL?
    ) throws(BundlerError) -> (copied: [LocatedDLL], missing: [String], visualCPlusPlusRuntime: [String]) {
        var copied: [LocatedDLL] = []
        var missing: [String] = []
        var visualCPlusPlusRuntime: [String] = []
        var seen: Set<String> = []
        var pending = [executable]
        while !pending.isEmpty {
            let binary = pending.removeFirst()
            for name in try imports(binary) where seen.insert(name.lowercased()).inserted {
                guard let dll = locate(name) else {
                    missing.append(name)
                    continue
                }
                switch dll.origin {
                case .build:
                    fallthrough
                case .swift where copiesSwiftLibraries:
                    copied.append(dll)
                    pending.append(dll.path)
                case .visualCPlusPlusRuntime where copiesSwiftLibraries && copiesVisualCPlusPlusRuntime:
                    if dll.path.isEmpty {
                        missing.append(name)
                    }
                    else {
                        copied.append(dll)
                        pending.append(dll.path)
                    }
                case .visualCPlusPlusRuntime:
                    visualCPlusPlusRuntime.append(name)
                case .swift, .system:
                    break
                }
            }
        }
        return (copied, missing, visualCPlusPlusRuntime)
    }
}

// MARK: - ResourceFile

/// Parses compiled `.res` files emitted by `rc.exe`.
enum ResourceFile {
    /// Win32 resource type or name identifier (numeric ID or uppercase string).
    enum Identifier: Equatable {
        /// Numeric ID (such as `3` for icons).
        case number(UInt16)
        /// String name (uppercased by `rc.exe`).
        case text(String)
    }

    /// Single parsed resource entry.
    struct Entry: Equatable {
        /// Resource type (such as `24` for a manifest).
        let type: Identifier
        /// Resource name.
        let name: Identifier
        /// Resource language ID.
        let language: UInt16
        /// Raw resource payload bytes.
        let data: [UInt8]
    }

    /// Parses resource entries from a `.res` file in order, skipping the leading empty header entry.
    ///
    /// - Parameter bytes: Raw `.res` file bytes.
    /// - Returns: Parsed resource entries.
    /// - Throws: ``BundlerError`` if the file is truncated.
    static func entries(in bytes: [UInt8]) throws(BundlerError) -> [Entry] {
        let reader = ByteReader(bytes: bytes, description: "the compiled resources")
        var entries: [Entry] = []
        var offset = 0
        while offset + 8 <= bytes.count {
            let dataSize = try Int(reader.uint32(at: offset))
            let headerSize = try Int(reader.uint32(at: offset + 4))
            var position = offset + 8
            let type = try identifier(reader, at: &position)
            let name = try identifier(reader, at: &position)
            let language = try reader.uint16(at: offset + headerSize - 10)
            let start = offset + headerSize
            let data = try reader.bytes(start ..< start + dataSize)
            if !(dataSize == 0 && type == .number(0)) {
                entries.append(Entry(type: type, name: name, language: language, data: data))
            }
            offset = (start + dataSize + 3) & ~3
        }
        return entries
    }

    /// Reads either a numeric resource ID (`0xFFFF` followed by `UInt16`) or a null-terminated UTF-16 string
    /// identifier.
    private static func identifier(_ reader: ByteReader, at position: inout Int) throws(BundlerError) -> Identifier {
        if try reader.uint16(at: position) == 0xFFFF {
            defer { position += 4 }
            return try .number(reader.uint16(at: position + 2))
        }
        var units: [UInt16] = []
        while true {
            let unit = try reader.uint16(at: position)
            position += 2
            if unit == 0 {
                break
            }
            units.append(unit)
        }
        return .text(String(decoding: units, as: UTF16.self))
    }
}

// MARK: - PortableExecutable

/// Edits Portable Executable (PE) binary headers produced during Windows bundling.
enum PortableExecutable {
    /// `IMAGE_SUBSYSTEM_WINDOWS_GUI`, launching without an attached console window.
    static let graphicalSubsystem: UInt16 = 2

    /// Patches a PE32/PE32+ optional header (offset 68) to use the Windows GUI subsystem so launching does not spawn a
    /// console window, while leaving the C runtime `main` entry point intact.
    ///
    /// - Parameter bytes: Input PE binary bytes.
    /// - Returns: Patched executable bytes.
    /// - Throws: ``BundlerError`` if `bytes` is not a valid PE32/PE32+ binary.
    static func settingGraphicalSubsystem(of bytes: [UInt8]) throws(BundlerError) -> [UInt8] {
        let reader = ByteReader(bytes: bytes, description: "the executable")
        let (optionalHeader, _) = try Self.optionalHeader(in: reader)
        let subsystem = optionalHeader + 68
        _ = try reader.uint16(at: subsystem)
        var result = bytes
        result[subsystem] = UInt8(graphicalSubsystem & 0xFF)
        result[subsystem + 1] = UInt8(graphicalSubsystem >> 8)
        return result
    }

    /// `IMAGE_DIRECTORY_ENTRY_SECURITY`, the index of the data directory of the certificate table, which holds the
    /// Authenticode signatures.
    static let securityDirectory = 4

    /// Returns whether a PE32/PE32+ binary has an Authenticode signature: a certificate table of some size in its
    /// optional header's data directories.
    ///
    /// - Parameter bytes: The binary's bytes.
    /// - Returns: `true` if the binary has a certificate table.
    /// - Throws: ``BundlerError`` if `bytes` is not a valid PE32/PE32+ binary.
    static func hasSignature(_ bytes: [UInt8]) throws(BundlerError) -> Bool {
        let reader = ByteReader(bytes: bytes, description: "the binary")
        let (optionalHeader, isPE32Plus) = try Self.optionalHeader(in: reader)
        let count = try reader.uint32(at: optionalHeader + (isPE32Plus ? 108 : 92))
        guard count > securityDirectory else {
            return false
        }
        let directory = optionalHeader + (isPE32Plus ? 112 : 96) + securityDirectory * 8
        return try reader.uint32(at: directory + 4) > 0
    }

    /// Throws unless the binary at `path` is for `architecture`, so that a build that ignored the architecture it was
    /// asked for doesn't go unnoticed.
    ///
    /// - Parameters:
    ///   - path: Absolute path to an executable or DLL.
    ///   - architecture: The architecture it must be for.
    /// - Throws: ``BundlerError`` if it's for another one, or isn't a valid binary.
    static func check(_ path: String, isFor architecture: WindowsArchitecture) throws(BundlerError) {
        let machine = try machine(of: FileSystem.read(path))
        guard machine == architecture.machine else {
            let found = WindowsArchitecture.allCases.first { $0.machine == machine }?.rawValue
                ?? "the machine 0x" + String(machine, radix: 16, uppercase: true)
            throw BundlerError("\(path.fileName) is for \(found), instead of \(architecture.rawValue)")
        }
    }

    /// Returns the `Machine` field of a binary's COFF header, which tells its architecture.
    ///
    /// - Parameter bytes: The binary's bytes.
    /// - Returns: The machine, such as `0x8664` for x86_64.
    /// - Throws: ``BundlerError`` if `bytes` is not a valid PE32/PE32+ binary.
    static func machine(of bytes: [UInt8]) throws(BundlerError) -> UInt16 {
        let reader = ByteReader(bytes: bytes, description: "the binary")
        let (optionalHeader, _) = try Self.optionalHeader(in: reader)
        return try reader.uint16(at: optionalHeader - 20)
    }

    /// Returns the offset of a PE32/PE32+ binary's optional header, and whether it's PE32+.
    private static func optionalHeader(in reader: ByteReader) throws(BundlerError) -> (Int, isPE32Plus: Bool) {
        let signature = try Int(reader.uint32(at: 0x3C))
        guard try reader.uint32(at: signature) == 0x0000_4550 else {
            throw BundlerError("\(reader.description) doesn't have the signature of the Portable Executable format")
        }
        let optionalHeader = signature + 24
        let magic = try reader.uint16(at: optionalHeader)
        guard magic == 0x10B || magic == 0x20B else {
            throw BundlerError("\(reader.description)'s optional header is neither PE32 nor PE32+")
        }
        return (optionalHeader, magic == 0x20B)
    }
}

// MARK: - ByteReader

/// Bounds-checked little-endian binary reader raising ``BundlerError`` on truncation.
struct ByteReader {
    /// Underlying byte buffer.
    let bytes: [UInt8]
    /// Human-readable label included in truncation error messages.
    let description: String

    /// Returns the slice at `range`, throwing if out of bounds.
    func bytes(_ range: Range<Int>) throws(BundlerError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw BundlerError("\(description) are cut short")
        }
        return Array(bytes[range])
    }

    /// Reads a little-endian `UInt16` at `offset`.
    func uint16(at offset: Int) throws(BundlerError) -> UInt16 {
        let pair = try bytes(offset ..< offset + 2)
        return UInt16(pair[0]) | UInt16(pair[1]) << 8
    }

    /// Reads a little-endian `UInt32` at `offset`.
    func uint32(at offset: Int) throws(BundlerError) -> UInt32 {
        let quad = try bytes(offset ..< offset + 4)
        return quad.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }
}
