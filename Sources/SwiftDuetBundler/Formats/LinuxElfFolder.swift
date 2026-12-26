import Foundation
import PathWorks

// MARK: - LinuxElfFolder

/// Implements the `LinuxElfFolder` format: a flat folder containing the executable, bundled shared libraries,
/// resources, desktop entry, and icons (written directly into the output directory alongside unrelated existing files).
///
/// ```text
/// <output directory>/
///     <executable>
///     <shared libraries from the build, plus Swift runtime libraries when Packaging is copy>
///     <package>_<target>.resources…
///     <AppID>.desktop
///     icons/hicolor/<N>x<N>/apps/<AppID>.png    (FreeDesktopIcon, and the other sizes made from Icon)
///     icons/hicolor/scalable/apps/<AppID>.svg   (FreeDesktopIcon)
///     icons/hicolor/<N>x<N>/mimetypes/…         (the icons of DocumentTypes, by MIME type; also in scalable)
///     mime/packages/<AppID>.xml                 (DocumentTypes that the system may not know)
///     Licenses/
/// ```
///
/// `Bundle.module` finds resource bundles beside the executable (`Bundle.main` on Linux), while `$ORIGIN` rpath lets
/// the executable load adjacent shared libraries.
///
/// When `Packaging: wrappe` is active, the executable, libraries, and resource bundles are packed into a single
/// self-extracting binary targeting `~/.local/share/<AppID>`, while the `.desktop` entry, icons, MIME types, and
/// `Licenses` remain alongside it.
///
/// With `Flatpak`, the same files go in the tree of a Flatpak instead, beside its manifest (see ``Layout``).
struct LinuxElfFolder: DistributableFormat {
    /// Bundler profile.
    let profile: Profile
    /// Format options.
    let options: LinuxElfFolderOptions
    /// Directory containing the configuration file, used to resolve relative profile paths.
    let configurationDirectory: String

    /// The icons of the folder: the application's, whose standard sizes that `PNGIcons` doesn't give are made from the
    /// profile's `Icon`, and those of `DocumentTypes`.
    var icons: [HicolorIcon] {
        let folder = FormatKey.linuxElfFolder.rawValue
        let key = options.usesDeprecatedIconKeys ? folder : "\(folder).FreeDesktopIcon"
        let application = HicolorIcon(
            context: .applications,
            name: profile.appID,
            svg: options.svgIcon.map { (options.usesDeprecatedIconKeys ? "\(key).SVGIcon" : key, $0) },
            pngs: options.pngIcons,
            pngsKey: "\(key).PNGIcons",
            source: profile.icon.map { ("Icon", $0) },
            madeSizes: profile.icon == nil
                ? []
                : HicolorIcon.standardSizes.filter { options.pngIcons[$0] == nil }
        )
        return [application] + profile.documentTypes.enumerated().compactMap { index, type in
            // In a Flatpak, only the declaration of a type can name its icon.
            options.flatpak == nil || type.isDeclared
                ? type.hicolorIcon(path: "DocumentTypes[\(index)]", prefix: documentIconPrefix)
                : nil
        }
    }

    /// What the names of the documents' icons start with: nothing, by which the desktop finds them by their MIME type,
    /// or, in a Flatpak, the application's identifier, without which it wouldn't show them to the desktop.
    var documentIconPrefix: String {
        options.flatpak == nil ? "" : profile.appID + "."
    }

    /// Whether the folder has an icon, from `Icon` or `FreeDesktopIcon`.
    static func hasIcon(profile: Profile, options: LinuxElfFolderOptions) -> Bool {
        profile.icon != nil || options.svgIcon != nil || !options.pngIcons.isEmpty
    }

    /// External CLI tools required (`ldd`, `magick` when sizes are made from an `Icon`, plus `wrappe` and `sha256sum`
    /// for `Packaging: wrappe`).
    var requiredTools: [Tool] {
        var tools: [Tool] = [.ldd]
        if icons.contains(where: { !$0.madeSizes.isEmpty }) {
            tools.append(.magick)
        }
        if options.packaging == .wrappe {
            tools += [.wrappe, .sha256sum]
        }
        if let flatpak = options.flatpak {
            tools += flatpak.requiredTools
        }
        return tools
    }

    /// `swift build` flags adding `-rpath=$ORIGIN` (plus `--static-swift-stdlib` when `Packaging: static`).
    ///
    /// Retains the toolchain's default stdlib rpath rather than passing `-no-toolchain-stdlib-rpath` because SwiftPM
    /// propagates that flag to macro plugins, preventing them from loading Swift runtime libraries.
    var buildArguments: [String] {
        ["-Xlinker", "-rpath=$ORIGIN"] + (options.packaging == .static ? ["--static-swift-stdlib"] : [])
    }

    /// Profile-referenced input files that must exist before building (`Icon` only when sizes are made from it).
    var namedFiles: [(key: String, path: String)] {
        icons.flatMap(\.namedFiles) + licenceFiles
            + (options.flatpak?.metaInfo.map { [("\(FormatKey.linuxElfFolder.rawValue).Flatpak.MetaInfo", $0)] } ?? [])
    }

    /// Warnings about what a Flatpak leaves out.
    var warnings: [String] {
        flatpakWarnings
    }

    /// Checks that each of `PNGIcons` is a PNG of the size it's given for, and that a Flatpak can be made.
    ///
    /// - Parameters:
    ///   - toolbox: Resolved CLI tools, among which are Flatpak's when the profile asks for its single file.
    ///   - version: Expanded application version (unused by this format).
    /// - Throws: ``BundlerError`` if a file isn't a PNG, if its width or height isn't its size, or if the Flatpak can't
    ///   be made.
    func checkBeforeBuilding(toolbox: Toolbox, version _: AppVersion) throws(BundlerError) {
        try checkFlatpak(toolbox: toolbox)
        for icon in icons {
            for size in icon.pngs.keys.sorted() {
                let path = resolve(icon.pngs[size] ?? "")
                let key = "\(profile.name).\(icon.pngsKey).\(size)"
                guard let (width, height) = try Self.pngDimensions(FileSystem.read(path)) else {
                    throw BundlerError("\(key) names \(path), which isn't a PNG")
                }
                guard width == size, height == size else {
                    throw BundlerError(
                        "\(key) names \(path), of \(width) by \(height) pixels instead of \(size) by \(size)"
                    )
                }
            }
        }
    }

    /// Returns the width and height in pixels of the PNG in `bytes`, from its `IHDR` chunk, or `nil` if it isn't a PNG.
    static func pngDimensions(_ bytes: [UInt8]) -> (width: Int, height: Int)? {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        // The signature, then the IHDR chunk's length (4 bytes), type, width and height (4 bytes each, big-endian).
        guard bytes.count >= 24, Array(bytes[0 ..< 8]) == signature,
              Array(bytes[12 ..< 16]) == Array("IHDR".utf8) else {
            return nil
        }
        func number(at offset: Int) -> Int {
            bytes[offset ..< offset + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        return (number(at: 16), number(at: 20))
    }

    /// Warns of a folder named `Linux`, in which the application doesn't find its resources.
    ///
    /// Foundation takes an executable in a directory of exactly that name for one in a bundle's
    /// `Contents/Linux/<executable>`, and gives `Bundle.main` the directory two levels above the executable's, where
    /// `Bundle.module` then looks for the resource bundles. With `Packaging: wrappe`, the application runs from the
    /// directory into which it unpacks itself, whatever the folder's name.
    ///
    /// - Parameter output: Absolute path of the output directory, whose name is the folder's without an archive.
    func folderWarnings(output: String) -> [String] {
        let name = options.tapeArchive == nil ? output.lastPathComponent : options.tapeArchive?.rootDirectory
        guard options.packaging != .wrappe, options.flatpak == nil, name == "Linux" else {
            return []
        }
        let subject = options.tapeArchive == nil
            ? "the output directory"
            : "\(profile.name).LinuxElfFolder.TapeArchive.RootDirectory"
        return ["""
        \(subject) is named Linux, a name with which Foundation doesn't find the application's resources beside its \
        executable, and the application may stop as it starts: use another name, such as \(profile.displayName)-Linux
        """]
    }

    /// Marker file name (`.desktop`, or a Flatpak's manifest) indicating an existing installation in `output`.
    func outputMarker(for _: PackageGraph.Product) -> String? {
        options.flatpak == nil ? profile.appID + ".desktop" : flatpakManifestName
    }

    /// The directory with a Flatpak's files, which is made again from nothing, and its single file.
    var replacedOutputs: [String] {
        options.flatpak.map { [profile.appID] + ($0.fileName.map { [$0] } ?? []) } ?? []
    }

    /// Optional `.tar` archive wrapper, or `nil` if unarchived.
    var archive: Archive? {
        options.tapeArchive.map(Archive.tar)
    }

    /// Folder output path (directly in `output`).
    func destination(in output: String) -> String {
        output
    }

    /// Target executable file name inside the folder.
    private func executableName(_ context: AssemblyContext) -> String {
        options.executableName ?? context.product.name
    }

    /// Where the files of a distributable go: together in a folder, or as Flatpak wants them.
    struct Layout: Equatable {
        /// The directory of the executable, with the libraries and the resource bundles beside it.
        let program: String
        /// The directory of `icons` and `mime`.
        let share: String
        /// The directory of the `.desktop` file.
        let desktopEntries: String
        /// The directory of the licences.
        let licences: String

        /// Everything directly in `folder`, except the licences, in `Licenses`.
        init(folder: String) {
            program = folder
            share = folder
            desktopEntries = folder
            licences = folder.appendingPathComponent("Licenses")
        }

        /// The tree of `/app`, the application's directory in its sandbox, at `root`.
        ///
        /// The program has a directory of its own in `lib`, because `Bundle.module` and the libraries' run-path look
        /// beside the executable.
        init(flatpak root: String, appID: String) {
            program = root.appendingPathComponents(["lib", appID])
            share = root.appendingPathComponent("share")
            desktopEntries = root.appendingPathComponents(["share", "applications"])
            licences = root.appendingPathComponents(["share", "licenses", appID])
        }
    }

    /// Assembles the Linux distribution folder at `destination`, or a Flatpak's manifest and files.
    ///
    /// - Parameters:
    ///   - context: Build outputs and package metadata.
    ///   - destination: Target directory (conflicting files are overwritten).
    /// - Throws: ``BundlerError`` if copying, generation, or tool invocation fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError) {
        try FileSystem.createDirectory(destination)
        guard let flatpak = options.flatpak else {
            try install(context, in: Layout(folder: destination))
            return
        }
        let root = destination.appendingPathComponent(profile.appID)
        if FileSystem.exists(root) {
            try FileSystem.remove(root)
        }
        try install(context, in: Layout(flatpak: root, appID: profile.appID))
        try finish(flatpak, executableName: executableName(context), root: root, in: destination, context: context)
    }

    /// Installs the executable and what goes with it where `layout` says.
    private func install(_ context: AssemblyContext, in layout: Layout) throws(BundlerError) {
        for directory in [layout.program, layout.share, layout.desktopEntries] {
            try FileSystem.createDirectory(directory)
        }
        let isPacked = options.packaging == .wrappe
        let folder = isPacked ? context.temporaryDirectory.appendingPathComponent("Folder") : layout.program
        try FileSystem.createDirectory(folder)
        let executableName = executableName(context)
        let built = context.binDirectory.appendingPathComponent(context.product.name)
        let executable = folder.appendingPathComponent(executableName)
        try FileSystem.copy(built, to: executable)
        let copiedBuildLibraries = try copyLibraries(of: built, to: folder, context: context)
        try context.processDebugSymbols(
            of: [executable] + copiedBuildLibraries,
            mode: profile.build.debugSymbols,
            fileExtension: ".debug",
            strippingWith: "--strip-unneeded",
            in: "the build",
            extract: { binary, debugFile throws(BundlerError) in
                try Subprocess.run(context.toolbox.path(of: .objcopy), ["--only-keep-debug", binary, debugFile])
            },
            link: { binary, debugFile throws(BundlerError) in
                try Subprocess.run(context.toolbox.path(of: .objcopy), ["--add-gnu-debuglink=\(debugFile)", binary])
            }
        )
        try context.copyResourceBundles(to: folder)
        if isPacked {
            let packed = layout.program.appendingPathComponent(executableName)
            try Wrappe.pack(
                folder,
                command: executableName,
                into: packed,
                appID: profile.appID,
                buildNumber: profile.buildNumber,
                compressionLevel: options.wrappeCompressionLevel,
                context: context
            )
            try FileSystem.makeExecutable(packed)
        }

        try installIcons(in: layout.share, context: context)
        try writeMIMETypes(in: layout.share, context: context)
        try copyLicences(for: .linux, to: layout.licences, context: context, packsWithWrappe: isPacked)

        let entry = Self.desktopEntry(
            profile: profile,
            options: options,
            version: context.version,
            executableName: executableName
        )
        let entryPath = layout.desktopEntries.appendingPathComponent(profile.appID + ".desktop")
        try FileSystem.write(Data(entry.utf8), to: entryPath)
    }

    // MARK: The .desktop file

    /// Builds the `.desktop` entry file by merging generated fields with the profile's `DesktopEntry` overrides.
    ///
    /// Sets `Exec` to the bare executable name and `StartupWMClass` to match Wayland `app_id` / X11 class, which
    /// SwiftDuet takes from the executable's name or, in a Flatpak, from the application's identifier. When
    /// `URLSchemes` or `DocumentTypes` are set, appends `%U` to `Exec` and merges `x-scheme-handler/<scheme>` and the
    /// documents' MIME types into `MimeType`.
    ///
    /// - Parameters:
    ///   - profile: Active profile.
    ///   - options: Format options.
    ///   - version: Expanded application version.
    ///   - executableName: Executable file name in the folder.
    /// - Returns: `.desktop` file contents.
    static func desktopEntry(
        profile: Profile,
        options: LinuxElfFolderOptions,
        version: AppVersion,
        executableName: String
    ) -> String {
        let handlers = profile.urlSchemes.map { "x-scheme-handler/\($0)" }
            + profile.documentTypes.compactMap(\.mimeType)
        let exec = DesktopEntry.execArgument(executableName) + (handlers.isEmpty ? "" : " %U")
        var keys: [(key: String, value: String)] = [
            ("Type", "Application"),
            ("Name", DesktopEntry.escape(profile.displayName)),
            ("Exec", DesktopEntry.escape(exec)),
        ]
        if hasIcon(profile: profile, options: options) {
            keys.append(("Icon", DesktopEntry.escape(profile.appID)))
        }
        keys.append(("Terminal", "false"))
        if !options.categories.isEmpty {
            keys.append(("Categories", DesktopEntry.list(options.categories)))
        }
        let windowClass = options.flatpak == nil ? executableName : profile.appID
        keys.append(("StartupWMClass", DesktopEntry.escape(windowClass)))
        keys.append(("X-AppVersion", DesktopEntry.escape(version.text)))
        for entry in options.desktopEntry.entries {
            let value = DesktopEntry.value(entry.value)
            if let index = keys.firstIndex(where: { $0.key == entry.key }) {
                keys[index].value = value
            }
            else {
                keys.append((entry.key, value))
            }
        }
        if !handlers.isEmpty {
            if let index = keys.firstIndex(where: { $0.key == "MimeType" }) {
                var types = keys[index].value
                if !types.isEmpty, !types.hasSuffix(";") {
                    types += ";"
                }
                let listed = types.split(separator: ";").map(String.init)
                keys[index].value = types + DesktopEntry.list(handlers.filter { !listed.contains($0) })
            }
            else {
                keys.append(("MimeType", DesktopEntry.list(handlers)))
            }
        }
        return "[Desktop Entry]\n" + keys.map { "\($0.key)=\($0.value)\n" }.joined()
    }

    // MARK: MIME types

    /// Writes the declarations of the document types that the system may not know into `mime/packages` in `folder`.
    private func writeMIMETypes(in folder: String, context: AssemblyContext) throws(BundlerError) {
        guard let xml = DocumentType.sharedMIMEInfo(
            for: profile.documentTypes,
            iconPrefix: documentIconPrefix
        ) else {
            return
        }
        let directory = folder.appendingPathComponents(["mime", "packages"])
        try FileSystem.createDirectory(directory)
        let name = profile.appID + ".xml"
        try FileSystem.write(Data(xml.utf8), to: directory.appendingPathComponent(name))
        context.report(.progress("Wrote the MIME types of DocumentTypes, mime/packages/\(name)"))
    }

    // MARK: Icons

    /// Installs ``icons`` into `icons/hicolor` in `folder`: PNGs drawn for their sizes and SVGs as they are, and the
    /// sizes made from an `Icon`.
    private func installIcons(in folder: String, context: AssemblyContext) throws(BundlerError) {
        for icon in icons {
            for size in icon.pngs.keys.sorted() {
                let path = try path(of: icon, size: "\(size)x\(size)", fileExtension: ".png", in: folder)
                try FileSystem.copy(resolve(icon.pngs[size] ?? ""), to: path)
            }
            if !icon.pngs.isEmpty {
                let sizes = icon.pngs.keys.sorted().map(String.init).joined(separator: ", ")
                context.report(.progress("Copied the icons of \(icon.pngsKey), of sizes \(sizes)"))
            }
            if let svg = icon.svg {
                let path = try path(of: icon, size: "scalable", fileExtension: ".svg", in: folder)
                try FileSystem.copy(resolve(svg.path), to: path)
                context.report(.progress("Copied the scalable icon from \(svg.path.fileName)"))
            }
            if let source = icon.source, !icon.madeSizes.isEmpty {
                try makeSizes(of: icon, from: resolve(source.path), in: folder, context: context)
            }
        }
    }

    /// Returns the path of `icon` of `size`, such as `64x64` or `scalable`, in the `icons/hicolor` of `folder`, after
    /// making its directory.
    private func path(
        of icon: HicolorIcon,
        size: String,
        fileExtension: String,
        in folder: String
    ) throws(BundlerError) -> String {
        let directory = folder.appendingPathComponents(["icons", "hicolor", size, icon.context.rawValue])
        try FileSystem.createDirectory(directory)
        return directory.appendingPathComponent(icon.name + fileExtension)
    }

    /// Renders the PNGs of the sizes of `icon` to make from the file `png` into `icons/hicolor` using `magick`.
    private func makeSizes(
        of icon: HicolorIcon,
        from png: String,
        in folder: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        let magick = context.toolbox.path(of: .magick)
        for size in icon.madeSizes {
            let pixels = "\(size)x\(size)"
            try Subprocess.run(magick, [
                png,
                "-background",
                "none",
                "-resize",
                pixels,
                "-gravity",
                "center",
                "-extent",
                pixels,
                "PNG32:" + path(of: icon, size: pixels, fileExtension: ".png", in: folder),
            ])
        }
        context.report(.progress("Made the icons of \(icon.madeSizes.count) sizes from \(png.fileName)"))
    }

    // MARK: Libraries

    /// Shared library entry parsed from `ldd` output.
    struct LinkedLibrary: Equatable {
        /// Requested soname, such as `libswiftCore.so`.
        let name: String
        /// Resolved library path, or `nil` if `not found`.
        let path: String?
    }

    /// Copies build-produced shared libraries (and Swift runtime libraries when `Packaging: copy`) beside `binary`,
    /// returning the destination paths of the copied build-produced libraries (excluding Swift toolchain libraries).
    ///
    /// Runs `ldd` with the toolchain runtime directory on `LD_LIBRARY_PATH` so transitive dependencies resolve even
    /// when intermediate shared libraries lack runtime search paths.
    @discardableResult
    private func copyLibraries(
        of binary: String,
        to folder: String,
        context: AssemblyContext
    ) throws(BundlerError) -> [String] {
        let runtimeDirectory = try Self.runtimeDirectory(swift: context.toolbox.path(of: .swift))
        let resolvedBin = FileSystem.resolvingSymlinks(context.binDirectory)
        let output = try Subprocess.run(
            context.toolbox.path(of: .ldd),
            [binary],
            environment: ["LD_LIBRARY_PATH": runtimeDirectory]
        )
        let libraries = Self.linkedLibraries(inLDDOutput: output).map { library in
            LinkedLibrary(name: library.name, path: library.path.map(FileSystem.resolvingSymlinks))
        }
        let selection = Self.selectLibraries(
            libraries,
            binDirectory: resolvedBin,
            runtimeDirectory: FileSystem.resolvingSymlinks(runtimeDirectory),
            copiesSwiftLibraries: options.packaging.copiesSwiftLibraries
        )
        for name in selection.missing {
            context.report(.warning("""
            \(binary.fileName) loads \(name), which ldd doesn't find, and must come with the system
            """))
        }
        var copiedBuild: [String] = []
        for library in selection.copied {
            guard let path = library.path else {
                continue
            }
            let destination = folder.appendingPathComponent(library.name)
            try FileSystem.copy(path, to: destination)
            if Self.isBuilt(path, in: resolvedBin) {
                copiedBuild.append(destination)
            }
        }
        if !selection.copied.isEmpty {
            context.report(.progress("Copied the libraries: \(selection.copied.map(\.name).joined(separator: ", "))"))
        }
        return copiedBuild
    }

    /// Whether the library at `path` is the build's, in `binDirectory` or below it.
    private static func isBuilt(_ path: String, in binDirectory: String) -> Bool {
        let directory = path.removingLastPathComponent
        return directory == binDirectory || directory.hasPrefix(binDirectory + "/")
    }

    /// Parses shared library entries from `ldd` output, skipping lines without `=>` (such as `linux-vdso.so.1` and the
    /// dynamic linker).
    ///
    /// - Parameter output: Raw output from `ldd`.
    /// - Returns: Parsed library entries in output order.
    static func linkedLibraries(inLDDOutput output: String) -> [LinkedLibrary] {
        output.split(separator: "\n").compactMap { line in
            guard let arrow = line.range(of: " => ") else {
                return nil
            }
            let name = line[..<arrow.lowerBound].trimmingWhitespace()
            var location = line[arrow.upperBound...].trimmingWhitespace()
            guard !name.isEmpty else {
                return nil
            }
            if location.hasPrefix("not found") {
                return LinkedLibrary(name: name, path: nil)
            }
            if let address = location.range(of: " (0x") {
                location = String(location[..<address.lowerBound])
            }
            return location.isEmpty ? nil : LinkedLibrary(name: name, path: location)
        }
    }

    /// Filters linked libraries into those to bundle beside the executable and unresolved (`not found`) names.
    ///
    /// Build-directory libraries are always copied, and Swift runtime libraries are copied when `copiesSwiftLibraries`
    /// is `true`; system libraries such as GTK and libc are left to the host system.
    ///
    /// - Parameters:
    ///   - libraries: Parsed `ldd` libraries with symlinks resolved.
    ///   - binDirectory: Resolved build binaries directory.
    ///   - runtimeDirectory: Resolved toolchain `lib/swift/linux` directory.
    ///   - copiesSwiftLibraries: Whether to bundle Swift runtime libraries.
    /// - Returns: Deduplicated libraries to copy and names of unresolved libraries.
    static func selectLibraries(
        _ libraries: [LinkedLibrary],
        binDirectory: String,
        runtimeDirectory: String,
        copiesSwiftLibraries: Bool
    ) -> (copied: [LinkedLibrary], missing: [String]) {
        var copied: [LinkedLibrary] = []
        var missing: [String] = []
        for library in libraries {
            guard let path = library.path else {
                if !missing.contains(library.name) {
                    missing.append(library.name)
                }
                continue
            }
            let isSwift = path.removingLastPathComponent == runtimeDirectory && copiesSwiftLibraries
            if isBuilt(path, in: binDirectory) || isSwift, !copied.contains(where: { $0.name == library.name }) {
                copied.append(library)
            }
        }
        return (copied, missing)
    }

    /// Returns the toolchain's `lib/swift/linux` runtime library directory via `swift -print-target-info`.
    private static func runtimeDirectory(swift: String) throws(BundlerError) -> String {
        guard let directory = try SwiftToolchain.runtimeLibraryPaths(swift: swift).first else {
            throw BundlerError("swift -print-target-info doesn't give the directory of Swift's libraries")
        }
        return directory
    }
}

// MARK: - DesktopEntry

/// Helpers implementing freedesktop.org `.desktop` entry syntax.
enum DesktopEntry {
    /// Characters requiring double quotes in `Exec` arguments.
    private static let reservedInExec = Set(" \t\n\"'\\><~|&;$*?#()`")

    /// Returns whether `key` conforms to `.desktop` key syntax (ASCII alphanumerics/`-` plus optional `[locale]`, as in
    /// `Comment[pt_BR]`).
    static func isValidKey(_ key: String) -> Bool {
        var name = Substring(key)
        if let bracket = key.firstIndex(of: "[") {
            let locale = key[key.index(after: bracket)...]
            guard locale.count > 1, locale.last == "]",
                  locale.dropLast().allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_@.-".contains($0)) }) else {
                return false
            }
            name = key[..<bracket]
        }
        return !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Escapes a string or localestring value (`\\`, `\n`, `\t`, `\r`, and `\s` for a leading space).
    static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "\\": result += #"\\"#
            case "\n": result += #"\n"#
            case "\t": result += #"\t"#
            case "\r": result += #"\r"#
            default: result.append(character)
            }
        }
        if result.hasPrefix(" ") {
            result = #"\s"# + result.dropFirst()
        }
        return result
    }

    /// Formats a list of strings as a semicolon-delimited `.desktop` `strings` value.
    static func list(_ texts: [String]) -> String {
        texts.map { escape($0).replacingOccurrences(of: ";", with: #"\;"#) + ";" }.joined()
    }

    /// Formats a `ConfigValue` for a `.desktop` entry (`strings` list, `true`/`false`, or escaped string).
    static func value(_ value: ConfigValue) -> String {
        if let texts = value.texts {
            return list(texts)
        }
        if let bool = value.bool {
            return bool ? "true" : "false"
        }
        return escape(value.text ?? "")
    }

    /// Quotes and escapes an `Exec` argument per the Desktop Entry specification (before string-value escaping),
    /// escaping `%` as `%%` so literal percent signs are not parsed as field codes.
    static func execArgument(_ text: String) -> String {
        let percent = text.replacingOccurrences(of: "%", with: "%%")
        guard percent.contains(where: reservedInExec.contains) else {
            return percent
        }
        var quoted = "\""
        for character in percent {
            if "\"`$\\".contains(character) {
                quoted.append("\\")
            }
            quoted.append(character)
        }
        return quoted + "\""
    }
}
