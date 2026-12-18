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
///     icons/hicolor/<N>x<N>/apps/<AppID>.png
///     install.sh
///     Licenses/
/// ```
///
/// `Bundle.module` finds resource bundles beside the executable (`Bundle.main` on Linux), while `$ORIGIN` rpath lets
/// the executable load adjacent shared libraries. `install.sh` installs the folder, `.desktop` file, and icons for the
/// current user.
///
/// When `Packaging: wrappe` is active, the executable, libraries, and resource bundles are packed into a single
/// self-extracting binary targeting `~/.local/share/<AppID>`, while the `.desktop` entry, icons, `install.sh`, and
/// `Licenses` remain alongside it.
struct LinuxElfFolder: DistributableFormat {
    /// Bundler profile.
    let profile: Profile
    /// Format options.
    let options: LinuxElfFolderOptions
    /// Directory containing the configuration file, used to resolve relative profile paths.
    let configurationDirectory: String

    /// Standard freedesktop hicolor icon sizes in pixels.
    static let iconSizes = [16, 24, 32, 48, 64, 128, 256, 512]

    /// External CLI tools required (`ldd`, `magick` when an icon is configured, plus `wrappe` and `sha256sum` for
    /// `Packaging: wrappe`).
    var requiredTools: [Tool] {
        var tools: [Tool] = [.ldd]
        if profile.icon != nil {
            tools.append(.magick)
        }
        if options.packaging == .wrappe {
            tools += [.wrappe, .sha256sum]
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

    /// Profile-referenced input files that must exist before building.
    var namedFiles: [(key: String, path: String)] {
        (profile.icon.map { [("Icon", $0)] } ?? []) + licenceFiles
    }

    /// Marker file name (`.desktop`) indicating an existing installation in `output`.
    func outputMarker(for _: PackageGraph.Product) -> String? {
        profile.appID + ".desktop"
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

    /// Assembles the Linux distribution folder at `destination`.
    ///
    /// - Parameters:
    ///   - context: Build outputs and package metadata.
    ///   - destination: Target directory (conflicting files are overwritten).
    /// - Throws: ``BundlerError`` if copying, generation, or tool invocation fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError) {
        try FileSystem.createDirectory(destination)
        let isPacked = options.packaging == .wrappe
        let folder = isPacked ? context.temporaryDirectory.appendingPathComponent("Folder") : destination
        try FileSystem.createDirectory(folder)
        let executableName = executableName(context)
        let built = context.binDirectory.appendingPathComponent(context.product.name)
        let executable = folder.appendingPathComponent(executableName)
        try FileSystem.copy(built, to: executable)
        let copiedBuildLibraries = try copyLibraries(of: built, to: folder, context: context)
        try processDebugSymbols(of: [executable] + copiedBuildLibraries, context: context)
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
            try FileSystem.makeExecutable(destination.appendingPathComponent(executableName))
        }

        if let icon = profile.icon {
            try makeIcons(from: resolve(icon), in: destination, context: context)
        }
        try copyLicences(
            for: .linux,
            to: destination.appendingPathComponent("Licenses"),
            context: context,
            packsWithWrappe: isPacked
        )

        let entry = Self.desktopEntry(
            profile: profile,
            options: options,
            version: context.version,
            executableName: executableName
        )
        try FileSystem.write(Data(entry.utf8), to: destination.appendingPathComponent(profile.appID + ".desktop"))
        let installer = destination.appendingPathComponent("install.sh")
        try FileSystem.write(
            Data(Self.installScript(profile: profile, executableName: executableName).utf8),
            to: installer
        )
        try FileSystem.makeExecutable(installer)
    }

    // MARK: The .desktop file

    /// Builds the `.desktop` entry file by merging generated fields with the profile's `DesktopEntry` overrides.
    ///
    /// Sets `Exec` to the bare executable name (rewritten to an absolute path by `install.sh`) and `StartupWMClass` to
    /// match Wayland `app_id` / X11 class until GTK registers an application ID. When `URLSchemes` are set, appends
    /// `%U` to `Exec` and merges `x-scheme-handler/<scheme>` into `MimeType`.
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
        let exec = DesktopEntry.execArgument(executableName) + (handlers.isEmpty ? "" : " %U")
        var keys: [(key: String, value: String)] = [
            ("Type", "Application"),
            ("Name", DesktopEntry.escape(profile.displayName)),
            ("Exec", DesktopEntry.escape(exec)),
        ]
        if profile.icon != nil {
            keys.append(("Icon", DesktopEntry.escape(profile.appID)))
        }
        keys.append(("Terminal", "false"))
        if !options.categories.isEmpty {
            keys.append(("Categories", DesktopEntry.list(options.categories)))
        }
        keys.append(("StartupWMClass", DesktopEntry.escape(executableName)))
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

    // MARK: install.sh

    /// Generates `install.sh` for per-user installation.
    ///
    /// Installs files into `~/.local/opt/<AppID>`, copies `.desktop` (with `Exec` rewritten to an absolute path) and
    /// icons into `$XDG_DATA_HOME` (`~/.local/share`), refreshes desktop/icon caches when tools exist, and registers
    /// `URLSchemes` via `xdg-mime`.
    ///
    /// - Parameters:
    ///   - profile: Active profile.
    ///   - executableName: Executable file name in the folder.
    /// - Returns: POSIX shell script text.
    static func installScript(profile: Profile, executableName: String) -> String {
        let execToken = DesktopEntry.escape(DesktopEntry.execArgument(executableName))
        return #"""
        #!/bin/sh
        # Installs \#(profile.displayName) for the user who runs this script, without administrator's rights:
        # the folder in ~/.local/opt/\#(profile.appID), and its .desktop file and icons where the desktop's menu
        # finds them.
        # sd-cli bundle wrote this script.
        
        set -eu
        
        app_id=\#(shellQuoted(profile.appID))
        executable=\#(shellQuoted(executableName))
        # What Exec names in the .desktop file, which becomes the absolute path of the executable.
        exec_token=\#(shellQuoted(execToken))
        
        source=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
        target="$HOME/.local/opt/$app_id"
        data="${XDG_DATA_HOME:-$HOME/.local/share}"
        
        # A path as an argument of a .desktop file's Exec, in double quotes, with the escapes of the file's strings.
        desktop_quote() {
            printf '%s' "$1" | sed -e 's/[\\"`$]/\\&/g' -e 's/%/%%/g' -e 's/\\/\\\\/g' -e 's/^/"/' -e 's/$/"/'
        }
        
        if [ "$source" != "$target" ]; then
            rm -rf "$target"
            mkdir -p "$(dirname -- "$target")"
            cp -R "$source" "$target"
        fi
        
        mkdir -p "$data/applications"
        exec_path=$(desktop_quote "$target/$executable")
        while IFS= read -r line || [ -n "$line" ]; do
            case $line in
                "Exec=$exec_token"*) printf 'Exec=%s%s\n' "$exec_path" "${line#"Exec=$exec_token"}" ;;
                *) printf '%s\n' "$line" ;;
            esac
        done < "$target/$app_id.desktop" > "$data/applications/$app_id.desktop"
        
        if [ -d "$target/icons" ]; then
            mkdir -p "$data/icons"
            cp -R "$target/icons/." "$data/icons/"
            if command -v gtk-update-icon-cache > /dev/null 2>&1; then
                gtk-update-icon-cache -q -t "$data/icons/hicolor" || true
            fi
        fi
        if command -v update-desktop-database > /dev/null 2>&1; then
            update-desktop-database -q "$data/applications" || true
        fi
        \#(schemeHandlers(profile))
        echo "Installed \#(profile.displayName) in $target"
        
        """#
    }

    /// Emits `xdg-mime` registration commands for `URLSchemes` (blank if no URL schemes are configured).
    static func schemeHandlers(_ profile: Profile) -> String {
        guard !profile.urlSchemes.isEmpty else {
            return ""
        }
        let types = profile.urlSchemes.map { shellQuoted("x-scheme-handler/\($0)") }.joined(separator: " ")
        return """
        
        # The application opens the URLs of its schemes.
        if command -v xdg-mime > /dev/null 2>&1; then
            xdg-mime default "$app_id.desktop" \(types) || true
        fi
        
        """
    }

    /// Wraps `text` in single quotes safe for POSIX shell scripts.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: Icons

    /// Renders hicolor PNG icons from the profile's source PNG into `icons/hicolor` using `magick`.
    private func makeIcons(from png: String, in folder: String, context: AssemblyContext) throws(BundlerError) {
        let magick = context.toolbox.path(of: .magick)
        for size in Self.iconSizes {
            let directory = folder.appendingPathComponents(["icons", "hicolor", "\(size)x\(size)", "apps"])
            try FileSystem.createDirectory(directory)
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
                "PNG32:" + directory.appendingPathComponent(profile.appID + ".png"),
            ])
        }
        let name = png.lastPathComponent ?? png
        context.report(.progress("Made the icons of \(Self.iconSizes.count) sizes from \(name)"))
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
            \(binary.lastPathComponent ?? binary) loads \(name), which ldd doesn't find, and must come with the system
            """))
        }
        var copiedBuild: [String] = []
        for library in selection.copied {
            guard let path = library.path else {
                continue
            }
            let destination = folder.appendingPathComponent(library.name)
            try FileSystem.copy(path, to: destination)
            let directory = path.removingLastPathComponent
            if directory == resolvedBin || directory.hasPrefix(resolvedBin + "/") {
                copiedBuild.append(destination)
            }
        }
        if !selection.copied.isEmpty {
            context.report(.progress("Copied the libraries: \(selection.copied.map(\.name).joined(separator: ", "))"))
        }
        return copiedBuild
    }

    /// Extracts `.debug` files into `context.outputDirectory` and/or strips unneeded symbols from `binaries` according
    /// to `profile.build.debugSymbols`, before packing with `wrappe` or archiving.
    private func processDebugSymbols(of binaries: [String], context: AssemblyContext) throws(BundlerError) {
        guard let mode = profile.build.debugSymbols else {
            return
        }
        switch mode {
        case .embedded:
            return
        case .separate:
            try FileSystem.createDirectory(context.outputDirectory)
            let objcopy = context.toolbox.path(of: .objcopy)
            let strip = context.toolbox.path(of: .strip)
            var extracted: [String] = []
            for binary in binaries {
                let name = binary.lastPathComponent ?? binary
                let debugName = name + ".debug"
                let debugFile = context.outputDirectory.appendingPathComponent(debugName)
                if FileSystem.exists(debugFile) {
                    try FileSystem.remove(debugFile)
                }
                try Subprocess.run(objcopy, ["--only-keep-debug", binary, debugFile])
                try Subprocess.run(strip, ["--strip-unneeded", binary])
                try Subprocess.run(objcopy, ["--add-gnu-debuglink=\(debugFile)", binary])
                extracted.append(debugName)
            }
            if !extracted.isEmpty {
                context
                    .report(
                        .progress(
                            "Extracted debug symbols (\(extracted.joined(separator: ", "))) and stripped binaries"
                        )
                    )
            }
        case .none:
            let strip = context.toolbox.path(of: .strip)
            for binary in binaries {
                try Subprocess.run(strip, ["--strip-unneeded", binary])
            }
            if !binaries.isEmpty {
                context.report(.progress("Stripped debug symbols from the build's binaries"))
            }
        }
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
            let directory = path.removingLastPathComponent
            let isBuilt = directory == binDirectory || directory.hasPrefix(binDirectory + "/")
            let isSwift = directory == runtimeDirectory && copiesSwiftLibraries
            if isBuilt || isSwift, !copied.contains(where: { $0.name == library.name }) {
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
