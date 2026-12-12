import Foundation
import PathWorks

// MARK: - LinuxElfFolder

/// Makes the `LinuxElfFolder` format: a folder with the executable and what it needs beside it, which is the output
/// directory itself, where other files can stay.
///
/// ```text
/// <output directory>/
///     <executable>
///     <the shared libraries of the build that it loads, and Swift's own with Packaging: copy>
///     <package>_<target>.resources…
///     <AppID>.desktop
///     icons/hicolor/<N>x<N>/apps/<AppID>.png
///     install.sh
///     Licenses/
/// ```
///
/// `Bundle.module` finds the resource bundles beside the executable, which is where `Bundle.main` is on Linux. The
/// executable finds the libraries there through the run-path `$ORIGIN`, which sd-cli bundle links it with, because
/// SwiftPM doesn't always. `install.sh` installs the folder for the user who runs it, with the `.desktop` file and the
/// icons where the desktop's menu finds them.
///
/// With `Packaging: wrappe`, the executable, the libraries and the resource bundles are packed into one executable,
/// which unpacks them into `~/.local/share/<AppID>` the first time it runs; the `.desktop` file, the icons,
/// `install.sh` and `Licenses` stay beside it, where the desktop and the user find them.
struct LinuxElfFolder: DistributableFormat {
    /// The profile.
    let profile: Profile
    /// The format's options.
    let options: LinuxElfFolderOptions
    /// The directory of the configuration file, which the profile's paths are relative to.
    let configurationDirectory: String

    /// The sizes of the icons, in pixels, which are hicolor's usual ones.
    static let iconSizes = [16, 24, 32, 48, 64, 128, 256, 512]

    /// The tools the profile needs: `ldd`, `magick` when the profile has an icon, and wrappe and `sha256sum` with
    /// `Packaging: wrappe`.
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

    /// The arguments for `swift build` that the format adds: the run-path `$ORIGIN`, where the libraries go, and
    /// `--static-swift-stdlib` with `Packaging: static`.
    ///
    /// The executable keeps the run-path of the toolchain's libraries, before `$ORIGIN`, which the compiler adds: it
    /// doesn't exist on other machines, which find the copies beside the executable. `-no-toolchain-stdlib-rpath` would
    /// remove it, but SwiftPM passes it to the macros' executables too, which then don't find Swift's libraries.
    var buildArguments: [String] {
        ["-Xlinker", "-rpath=$ORIGIN"] + (options.packaging == .static ? ["--static-swift-stdlib"] : [])
    }

    /// The files the profile names: its icon.
    var namedFiles: [(key: String, path: String)] {
        profile.icon.map { [("Icon", $0)] } ?? []
    }

    /// The `.desktop` file, which shows that the output directory holds a folder of the same application.
    func outputMarker(for _: PackageGraph.Product) -> String? {
        profile.appID + ".desktop"
    }

    /// The tar archive of `TapeArchive`, made with `tar`, or `nil`.
    var archive: Archive? {
        options.tapeArchive.map(Archive.tar)
    }

    /// The folder's location: the output directory itself.
    func destination(in output: String) -> String {
        output
    }

    /// The executable's name in the folder.
    private func executableName(_ context: AssemblyContext) -> String {
        options.executableName ?? context.product.name
    }

    /// Makes the folder.
    ///
    /// - Parameters:
    ///   - context: The build and the package.
    ///   - destination: The folder's location, whose files of the same names are replaced.
    /// - Throws: ``BundlerError`` if a file can't be copied or written, or a tool fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError) {
        try FileSystem.createDirectory(destination)
        let isPacked = options.packaging == .wrappe
        let folder = isPacked ? context.temporaryDirectory.appendingPathComponent("Folder") : destination
        try FileSystem.createDirectory(folder)
        let executableName = executableName(context)
        let built = context.binDirectory.appendingPathComponent(context.product.name)
        try FileSystem.copy(built, to: folder.appendingPathComponent(executableName))
        try copyLibraries(of: built, to: folder, context: context)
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
        if profile.includesLicences {
            try context.copyLicences(
                for: .linux,
                to: destination.appendingPathComponent("Licenses"),
                packsWithWrappe: isPacked
            )
        }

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

    /// The `.desktop` file of the folder: the keys sd-cli bundle writes, and the profile's `DesktopEntry` over them.
    ///
    /// `Exec` names the executable alone, which `install.sh` makes absolute; `StartupWMClass` is the executable's
    /// name, which is the windows' `app_id` on Wayland and their class on X11 while GTK's application has no ID, so
    /// that the desktop matches them with the file. With `URLSchemes`, `Exec` passes the URLs, `%U`, and `MimeType`
    /// has `x-scheme-handler/<scheme>` for each, after the types of a `MimeType` of `DesktopEntry`.
    ///
    /// - Parameters:
    ///   - profile: The profile.
    ///   - options: The format's options.
    ///   - version: The version, with its macros replaced.
    ///   - executableName: The executable's name in the folder.
    /// - Returns: The file's text.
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

    /// The text of `install.sh`, which installs the folder for the user who runs it.
    ///
    /// It copies the folder to `~/.local/opt/<AppID>`, replacing what's there, the `.desktop` file to the applications
    /// of `$XDG_DATA_HOME`, `~/.local/share` by default, with the executable in `Exec` made absolute, and the icons to
    /// its icons; then it refreshes the desktop's caches of them, when their tools are there, and, with `URLSchemes`,
    /// makes the application the handler of its schemes with `xdg-mime`.
    ///
    /// - Parameters:
    ///   - profile: The profile.
    ///   - executableName: The executable's name in the folder.
    /// - Returns: The script.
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

    /// The lines of `install.sh` that make the application the handler of its URL schemes, with `xdg-mime`, when it's
    /// there, between empty lines; nothing if the profile has no `URLSchemes`.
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

    /// A text in single quotes, for the shell.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: Icons

    /// Makes the icons of hicolor's sizes from the profile's PNG, with `magick`, in `icons/hicolor` of the folder.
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

    /// A shared library that a binary loads, as `ldd` lists it.
    struct LinkedLibrary: Equatable {
        /// The name the binary asks for, such as `libswiftCore.so`.
        let name: String
        /// Where the dynamic linker finds it, or `nil` if it doesn't.
        let path: String?
    }

    /// Copies the shared libraries of the build that the executable loads, and Swift's own with `Packaging: copy`,
    /// beside it.
    ///
    /// `ldd` lists them all, those that the libraries load in turn too; it runs with the toolchain's libraries in
    /// `LD_LIBRARY_PATH`, so that it finds them even for a library of the build linked without their run-path.
    private func copyLibraries(of binary: String, to folder: String, context: AssemblyContext) throws(BundlerError) {
        let runtimeDirectory = try Self.runtimeDirectory(swift: context.toolbox.path(of: .swift))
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
            binDirectory: FileSystem.resolvingSymlinks(context.binDirectory),
            runtimeDirectory: FileSystem.resolvingSymlinks(runtimeDirectory),
            copiesSwiftLibraries: options.packaging.copiesSwiftLibraries
        )
        for name in selection.missing {
            context.report(.warning("""
            \(binary.lastPathComponent ?? binary) loads \(name), which ldd doesn't find, and must come with the system
            """))
        }
        for library in selection.copied {
            guard let path = library.path else {
                continue
            }
            try FileSystem.copy(path, to: folder.appendingPathComponent(library.name))
        }
        if !selection.copied.isEmpty {
            context.report(.progress("Copied the libraries: \(selection.copied.map(\.name).joined(separator: ", "))"))
        }
    }

    /// The libraries in the output of `ldd`, in order: those it finds with their paths, and those it doesn't.
    ///
    /// The lines without `=>`, the kernel's `linux-vdso.so.1` and the dynamic linker, are left out.
    ///
    /// - Parameter output: What `ldd` writes for a binary.
    /// - Returns: The libraries.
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

    /// The libraries to copy beside the executable, and those that the dynamic linker doesn't find.
    ///
    /// The libraries in the build's directory, or a directory inside it, are always copied, and those in the
    /// toolchain's runtime directory unless the profile takes Swift's libraries from the system. The others, such as
    /// GTK's and the C library, come with the system.
    ///
    /// - Parameters:
    ///   - libraries: The libraries that `ldd` lists, with the symbolic links of their paths resolved.
    ///   - binDirectory: The build's directory, resolved likewise.
    ///   - runtimeDirectory: The toolchain's `lib/swift/linux`, resolved likewise.
    ///   - copiesSwiftLibraries: Whether the toolchain's libraries are copied.
    /// - Returns: The libraries to copy, each once, and the names of those that aren't found.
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

    /// The directory of the toolchain's Swift libraries, `lib/swift/linux`, from `swift -print-target-info`.
    private static func runtimeDirectory(swift: String) throws(BundlerError) -> String {
        guard let directory = try SwiftToolchain.runtimeLibraryPaths(swift: swift).first else {
            throw BundlerError("swift -print-target-info doesn't give the directory of Swift's libraries")
        }
        return directory
    }
}

// MARK: - DesktopEntry

/// The syntax of `.desktop` files, from freedesktop.org's Desktop Entry Specification.
enum DesktopEntry {
    /// The characters that make an argument of `Exec` need quotes.
    private static let reservedInExec = Set(" \t\n\"'\\><~|&;$*?#()`")

    /// Whether a key is one that a `.desktop` file can have: letters, digits and `-`, with a locale in brackets if it
    /// has one, as in `Comment[pt_BR]`.
    static func isValidKey(_ key: String) -> Bool {
        var name = Substring(key)
        if let bracket = key.firstIndex(of: "[") {
            let locale = key[key.index(after: bracket)...]
            guard locale.count > 1, locale.last == "]",
                  locale.dropLast().allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_@.-".contains($0)) })
            else {
                return false
            }
            name = key[..<bracket]
        }
        return !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// A text as the value of a key of type `string` or `localestring`, with the specification's escapes:
    /// `\\`, `\n`, `\t`, `\r`, and `\s` for a leading space.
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

    /// A list of texts as a value of type `strings`: each escaped, with `;` in it as `\;`, and each followed by `;`.
    static func list(_ texts: [String]) -> String {
        texts.map { escape($0).replacingOccurrences(of: ";", with: #"\;"#) + ";" }.joined()
    }

    /// A value of `DesktopEntry`: a list as ``list(_:)`` writes it, a Boolean as `true` or `false`, and anything else
    /// as its text.
    static func value(_ value: ConfigValue) -> String {
        if let texts = value.texts {
            return list(texts)
        }
        if let bool = value.bool {
            return bool ? "true" : "false"
        }
        return escape(value.text ?? "")
    }

    /// A program's path or name as an argument of `Exec`, before the escapes of the file's strings: in double quotes,
    /// with `"`, `` ` ``, `$` and `\` escaped, if it has a reserved character; and with `%` as `%%`, which isn't a
    /// field code.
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
