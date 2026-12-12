import Foundation
import PathWorks

// MARK: - WindowsExeFolder

/// Makes the `WindowsExeFolder` format: a folder with the executable and what it needs beside it, which is the output
/// directory itself, where other files can stay.
///
/// ```text
/// <output directory>/
///     <ExecutableName>.exe
///     <the DLLs of the build that it imports, and Swift's own with Packaging: copy>
///     <package>_<target>.bundle…
///     Licenses/
/// ```
///
/// The executable gets its identity after it's built: its icon, its version information and its manifest, compiled by
/// the Windows SDK's `rc.exe` and put into it with Windows's `UpdateResourceW`, and the graphical subsystem, so that it
/// opens no console window. They're added afterwards because the options of `swift build` reach every binary that it
/// links, the build's DLLs among them. Windows finds the DLLs beside the executable, the first directory it searches,
/// and `Bundle.module` the resource bundles, beside `Bundle.main`.
///
/// With `Packaging: static`, Swift's runtime is linked into the executable and the build's DLLs, which then import only
/// the Visual C++ runtime's DLLs; a debug build can't be, because Swift's static Foundation clashes with
/// `SwiftOnoneSupport`, so it's packed as `Packaging: wrappe` packs it, with a warning. With `Packaging: wrappe`, the
/// folder is packed into one executable, which unpacks it into the user's local application data the first time it
/// runs; only `Licenses` stays beside it. The folder carries the Visual C++ runtime's DLLs, which are Microsoft's, only
/// with `AddVisualC++Runtime: true` and a `Packaging` other than `system`; otherwise the system must have them from
/// Microsoft's Visual C++ Redistributable.
struct WindowsExeFolder: DistributableFormat {
    /// The profile.
    let profile: Profile
    /// The format's options.
    let options: WindowsExeFolderOptions
    /// The directory of the configuration file, which the profile's paths are relative to.
    let configurationDirectory: String

    /// The sizes of the icon's images, in pixels, which Explorer and the taskbar choose from.
    static let iconSizes = [256, 128, 64, 48, 32, 16]

    /// The language of the executable's resources, English (United States), whose code page in the version information
    /// is Unicode's, 1200.
    static let resourceLanguage = 0x0409

    /// The tools the profile needs: the toolchain's `llvm-objdump`, `rc`, `magick` when an `.ico` is made from the
    /// profile's `Icon`, and wrappe when the folder is packed.
    var requiredTools: [Tool] {
        var tools: [Tool] = [.objdump, .rc]
        if options.ico == nil, profile.icon != nil {
            tools.append(.magick)
        }
        if isPacked {
            tools.append(.wrappe)
        }
        return tools
    }

    /// Whether the build links Swift's runtime statically: with `Packaging: static`, in a release build.
    var linksStatically: Bool {
        options.packaging == .static && profile.configuration == .release
    }

    /// Whether the folder is packed into one executable with wrappe: with `Packaging: wrappe`, and with
    /// `Packaging: static` in a debug build, which can't link Swift's runtime statically.
    var isPacked: Bool {
        options.packaging == .wrappe || (options.packaging == .static && profile.configuration == .debug)
    }

    /// The warning that `Packaging: static` is packed with wrappe instead in a debug build.
    var warnings: [String] {
        guard options.packaging == .static, profile.configuration == .debug else {
            return []
        }
        return ["""
        \(profile.name) has Packaging: static, which can't link Swift's runtime statically into a debug build on \
        Windows, whose static Foundation clashes with SwiftOnoneSupport: its folder is packed with wrappe instead, as \
        Packaging: wrappe does
        """]
    }

    /// `--static-swift-stdlib` when the build links Swift's runtime statically. What the format adds to the
    /// executable itself, it adds after the build, because `swift build`'s options reach the DLLs too.
    var buildArguments: [String] {
        linksStatically ? ["--static-swift-stdlib"] : []
    }

    /// The files the profile names: its `.ico`, or else its icon.
    var namedFiles: [(key: String, path: String)] {
        if let ico = options.ico {
            return [("\(FormatKey.windowsExeFolder.rawValue).Ico", ico)]
        }
        return profile.icon.map { [("Icon", $0)] } ?? []
    }

    /// The executable, which shows that the output directory holds a folder of the same application.
    func outputMarker(for product: PackageGraph.Product) -> String? {
        executableName(of: product) + ".exe"
    }

    /// The zip archive of `ZipArchive`, made with `Compress-Archive`, or `nil`.
    var archive: Archive? {
        options.zipArchive.map(Archive.compressArchive)
    }

    /// The folder's location: the output directory itself.
    func destination(in output: String) -> String {
        output
    }

    /// Checks that the version's numbers, and the build number, fit the version information's, which are 16 bits.
    ///
    /// - Parameters:
    ///   - toolbox: The tools, which this format doesn't check.
    ///   - version: The version, with its macros replaced.
    /// - Throws: ``BundlerError`` if a number is greater than 65535.
    func checkBeforeBuilding(toolbox _: Toolbox, version: AppVersion) throws(BundlerError) {
        _ = try Self.fileVersion(version, buildNumber: profile.buildNumber)
    }

    /// The executable's name in the folder, without `.exe`.
    private func executableName(of product: PackageGraph.Product) -> String {
        options.executableName ?? product.name
    }

    /// Makes the folder.
    ///
    /// - Parameters:
    ///   - context: The build and the package.
    ///   - destination: The folder's location, whose files of the same names are replaced.
    /// - Throws: ``BundlerError`` if a file can't be copied or written, or a tool fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError) {
        let folder = isPacked ? context.temporaryDirectory.appendingPathComponent("Folder") : destination
        try FileSystem.createDirectory(folder)

        let executableName = executableName(of: context.product) + ".exe"
        let executable = folder.appendingPathComponent(executableName)
        let built = context.binDirectory.appendingPathComponent(context.product.name + ".exe")
        try FileSystem.copy(built, to: executable)
        try giveIdentity(to: executable, context: context)
        try copyDLLs(of: executable, to: folder, context: context)
        try context.copyResourceBundles(to: folder)

        if isPacked {
            try Wrappe.pack(
                folder,
                command: executableName,
                into: destination.appendingPathComponent(executableName),
                appID: profile.appID,
                buildNumber: profile.buildNumber,
                compressionLevel: options.wrappeCompressionLevel,
                context: context
            )
        }
        if profile.includesLicences {
            try context.copyLicences(
                for: .windows,
                to: destination.appendingPathComponent("Licenses"),
                packsWithWrappe: isPacked
            )
        }
    }

    // MARK: The executable's identity

    /// Gives the executable its icon, version information and manifest, and, unless the profile asks for a console, the
    /// graphical subsystem.
    private func giveIdentity(to executable: String, context: AssemblyContext) throws(BundlerError) {
        let directory = context.temporaryDirectory.appendingPathComponent("Resources")
        try FileSystem.createDirectory(directory)

        var icon: String?
        if let ico = options.ico {
            icon = resolve(ico)
        }
        else if let png = profile.icon {
            let ico = directory.appendingPathComponent("Icon.ico")
            try Subprocess.run(context.toolbox.path(of: .magick), [
                resolve(png),
                "-background",
                "none",
                "-define",
                "icon:auto-resize=" + Self.iconSizes.map(String.init).joined(separator: ","),
                ico,
            ])
            context.report(.progress("Made Icon.ico from \(png.lastPathComponent ?? png)"))
            icon = ico
        }

        let manifest = directory.appendingPathComponent("Application.manifest")
        try FileSystem.write(Data(Self.manifest(dpiAwareness: options.dpiAwareness).utf8), to: manifest)
        let script = directory.appendingPathComponent("Resources.rc")
        let text = try Self.resourceScript(
            profile: profile,
            options: options,
            version: context.version,
            originalFilename: executable.lastPathComponent ?? executable,
            icon: icon,
            manifest: manifest
        )
        try FileSystem.write(Data(text.utf8), to: script)
        let compiled = directory.appendingPathComponent("Resources.res")
        try Subprocess.run(context.toolbox.path(of: .rc), ["/nologo", "/fo", compiled, script])

        let entries = try ResourceFile.entries(in: FileSystem.read(compiled))
        try ExecutableResources.update(executable, with: entries)
        var described = ["the version information", "the manifest"]
        if icon != nil {
            described.insert("the icon", at: 0)
        }
        if !options.console {
            let bytes = try PortableExecutable.settingGraphicalSubsystem(of: FileSystem.read(executable))
            try FileSystem.write(Data(bytes), to: executable)
            described.append("the graphical subsystem")
        }
        let list = described.dropLast().joined(separator: ", ") + " and " + (described.last ?? "")
        context.report(.progress("Gave \(executable.lastPathComponent ?? executable) \(list)"))
    }

    /// The four numbers of the version information: the version's `X.Y.Z`, and the build number, or 0.
    ///
    /// - Parameters:
    ///   - version: The version.
    ///   - buildNumber: The profile's build number, or `nil`.
    /// - Returns: The numbers.
    /// - Throws: ``BundlerError`` if a number is greater than 65535, the greatest the version information holds.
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

    /// The resource script of the executable: its icon, its manifest and its version information, in UTF-8.
    ///
    /// The version information's numbers are ``fileVersion(_:buildNumber:)``'s; its texts are the whole version as
    /// `ProductVersion`, the profile's `Name` as `ProductName`, and `FileDescription` unless the options give another,
    /// `CompanyName` when they give one, `LegalCopyright` when the profile has one, and the executable's name.
    ///
    /// - Parameters:
    ///   - profile: The profile.
    ///   - options: The format's options.
    ///   - version: The version, with its macros replaced.
    ///   - originalFilename: The executable's name, with `.exe`.
    ///   - icon: The absolute path of the `.ico` file, or `nil`.
    ///   - manifest: The absolute path of the manifest.
    /// - Returns: The script.
    /// - Throws: ``BundlerError`` if a number of the version is greater than 65535.
    static func resourceScript(
        profile: Profile,
        options: WindowsExeFolderOptions,
        version: AppVersion,
        originalFilename: String,
        icon: String?,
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

    /// A text as a string of a resource script: in double quotes, with `"` doubled, `\` escaped, and the control
    /// characters that have escapes written with them.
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

    /// The executable's manifest: its awareness of the screens' scales, Windows 10 and 11 as the systems it's made for,
    /// version 6 of the common controls, whose look the system's message boxes take, and the rights of the user who
    /// runs it, so that Windows never asks for an administrator's.
    ///
    /// - Parameter dpiAwareness: The awareness of the screens' scales.
    /// - Returns: The manifest's XML.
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

    // MARK: DLLs

    /// Where a DLL that a binary imports is found.
    enum DLLOrigin: Equatable {
        /// Among the build's products.
        case build
        /// In a directory of the toolchain's Swift libraries.
        case swift
        /// In the system's directory, or an API set, which the system resolves.
        case system
        /// Microsoft's Visual C++ runtime, which the system must have from Microsoft's Visual C++ Redistributable.
        case visualCPlusPlusRuntime
    }

    /// A DLL that a binary imports, and where it's found.
    struct LocatedDLL: Equatable {
        /// Its name, such as `swiftCore.dll`.
        let name: String
        /// Its absolute path, which is empty for an API set and for a DLL of the Visual C++ runtime that isn't found.
        let path: String
        /// Where it's found.
        let origin: DLLOrigin
    }

    /// Copies the DLLs of the build that the executable imports, and Swift's own unless the profile takes them from the
    /// system, beside it, and Microsoft's Visual C++ runtime's only if the profile asks for them too.
    private func copyDLLs(of executable: String, to folder: String, context: AssemblyContext) throws(BundlerError) {
        let objdump = context.toolbox.path(of: .objdump)
        let runtimeDirectories = try SwiftToolchain.runtimeLibraryPaths(swift: context.toolbox.path(of: .swift))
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
                    systemDirectory: systemDirectory
                )
            }
        )
        for name in selection.missing {
            context.report(.warning("""
            \(executable.lastPathComponent ?? executable) imports \(name), which isn't in the build, the toolchain or \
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
    }

    /// The names of the DLLs in the output of `llvm-objdump -p`, each once, in order: those it imports, and those whose
    /// loading it delays.
    ///
    /// - Parameter output: What `llvm-objdump -p` writes for a binary.
    /// - Returns: The DLLs' names.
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

    /// Where a DLL is found: among the build's products, in the toolchain's directories in their order, or in the
    /// system's; an API set, whose name starts with `api-ms-` or `ext-ms-`, is the system's, and a DLL of the Visual
    /// C++ runtime is that runtime's, wherever it's found, with an empty path if it isn't.
    ///
    /// - Returns: The DLL, or `nil` if it's in none of them.
    static func locate(
        _ name: String,
        binDirectory: String,
        runtimeDirectories: [String],
        systemDirectory: String
    ) -> LocatedDLL? {
        let lowercased = name.lowercased()
        if lowercased.hasPrefix("api-ms-") || lowercased.hasPrefix("ext-ms-") {
            return LocatedDLL(name: name, path: "", origin: .system)
        }
        let isRuntime = isVisualCPlusPlusRuntime(name)
        let candidates = [(binDirectory, DLLOrigin.build)] + runtimeDirectories.map { ($0, .swift) }
            + [(systemDirectory, .system)]
        for (directory, origin) in candidates {
            let path = directory.appendingPathComponent(name)
            if FileSystem.exists(path) {
                return LocatedDLL(name: name, path: path, origin: isRuntime ? .visualCPlusPlusRuntime : origin)
            }
        }
        return isRuntime ? LocatedDLL(name: name, path: "", origin: .visualCPlusPlusRuntime) : nil
    }

    /// Whether a DLL is one of Microsoft's Visual C++ Redistributable, such as `vcruntime140.dll`, `msvcp140_1.dll` or
    /// `ucrtbase.dll`: a name that starts with one of its libraries' and goes on with their version's digits.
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

    /// The DLLs to copy beside the executable, those that aren't found, and the Visual C++ runtime's.
    ///
    /// The build's DLLs are always copied, and the toolchain's unless the profile takes Swift's libraries from the
    /// system; the DLLs that those import are followed in turn. The system's are left where they are, and so are the
    /// Visual C++ runtime's, which are Microsoft's, unless both the toolchain's and they are copied; one that must be
    /// copied but isn't found is missing.
    ///
    /// - Parameters:
    ///   - executable: The executable.
    ///   - copiesSwiftLibraries: Whether the toolchain's DLLs are copied.
    ///   - copiesVisualCPlusPlusRuntime: Whether the Visual C++ runtime's DLLs are copied, when the toolchain's are.
    ///   - imports: The DLLs that a binary imports.
    ///   - locate: Where a DLL is found, or `nil`.
    /// - Returns: The DLLs to copy, each once, the names of those that aren't found, and the names of the Visual C++
    /// runtime's that are left out.
    /// - Throws: What `imports` throws.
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

/// The resources of a compiled resource file, a `.res`, as `rc.exe` writes it.
enum ResourceFile {
    /// A resource's type or name: a number, or a text.
    enum Identifier: Equatable {
        /// A number, such as `3` for an icon.
        case number(UInt16)
        /// A text, in capitals as `rc.exe` writes it.
        case text(String)
    }

    /// A resource.
    struct Entry: Equatable {
        /// Its type, such as `24` for a manifest.
        let type: Identifier
        /// Its name.
        let name: Identifier
        /// Its language.
        let language: UInt16
        /// Its bytes.
        let data: [UInt8]
    }

    /// The resources of a `.res` file, in order, without the empty one that starts it.
    ///
    /// Each resource has a header, aligned to 4 bytes: the size of its data and of the header, its type and name, a
    /// number or a text each, then its version of the data, flags, language, version and characteristics; its data
    /// follows, aligned to 4 bytes too.
    ///
    /// - Parameter bytes: The file's bytes.
    /// - Returns: The resources.
    /// - Throws: ``BundlerError`` if the file is cut short.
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

    /// Reads a type or a name: `0xFFFF` followed by a number, or a text in UTF-16 that ends with a 0.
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

/// What sd-cli bundle changes in an executable's headers, in the Portable Executable format.
enum PortableExecutable {
    /// The graphical subsystem, `IMAGE_SUBSYSTEM_WINDOWS_GUI`, whose programs Windows starts without a console.
    static let graphicalSubsystem: UInt16 = 2

    /// An executable with the graphical subsystem in its optional header, so that Windows starts it without a console
    /// window; its entry point stays the C runtime's for `main`.
    ///
    /// The optional header follows the signature, `PE\0\0`, at the offset at `0x3C`, and the COFF header of 20 bytes;
    /// its subsystem is at 68 bytes, in PE32 and PE32+ alike.
    ///
    /// - Parameter bytes: The executable's bytes.
    /// - Returns: The bytes, changed.
    /// - Throws: ``BundlerError`` if the bytes aren't an executable's.
    static func settingGraphicalSubsystem(of bytes: [UInt8]) throws(BundlerError) -> [UInt8] {
        let reader = ByteReader(bytes: bytes, description: "the executable")
        let signature = try Int(reader.uint32(at: 0x3C))
        guard try reader.uint32(at: signature) == 0x0000_4550 else {
            throw BundlerError("the executable doesn't have the signature of the Portable Executable format")
        }
        let optionalHeader = signature + 24
        let magic = try reader.uint16(at: optionalHeader)
        guard magic == 0x10B || magic == 0x20B else {
            throw BundlerError("the executable's optional header is neither PE32 nor PE32+")
        }
        let subsystem = optionalHeader + 68
        _ = try reader.uint16(at: subsystem)
        var result = bytes
        result[subsystem] = UInt8(graphicalSubsystem & 0xFF)
        result[subsystem + 1] = UInt8(graphicalSubsystem >> 8)
        return result
    }
}

// MARK: - ByteReader

/// Reads little-endian numbers from bytes, with an error when they're cut short.
struct ByteReader {
    /// The bytes.
    let bytes: [UInt8]
    /// What the bytes are, for the error.
    let description: String

    /// The bytes in a range.
    func bytes(_ range: Range<Int>) throws(BundlerError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw BundlerError("\(description) are cut short")
        }
        return Array(bytes[range])
    }

    /// The 16-bit number at an offset.
    func uint16(at offset: Int) throws(BundlerError) -> UInt16 {
        let pair = try bytes(offset ..< offset + 2)
        return UInt16(pair[0]) | UInt16(pair[1]) << 8
    }

    /// The 32-bit number at an offset.
    func uint32(at offset: Int) throws(BundlerError) -> UInt32 {
        let quad = try bytes(offset ..< offset + 4)
        return quad.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }
}
