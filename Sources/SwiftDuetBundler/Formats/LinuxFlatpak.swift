import Foundation
import PathWorks

// MARK: - Flatpak

/// The Flatpak that holds the finished folder: the manifest with which `flatpak-builder` makes it and the files that it
/// installs and, when the profile names one, the single file that people install.
///
/// ```text
/// <output directory>/
///     <AppID>.yml                               the manifest
///     <AppID>/                                  what the manifest copies into /app
///         bin/<executable>                      a link to the one in lib
///         lib/<AppID>/                          the executable, the libraries and the resource bundles
///         share/applications/<AppID>.desktop
///         share/icons, share/mime, share/licenses/<AppID>
///         share/metainfo/<AppID>.metainfo.xml   (MetaInfo)
///     <FileName>                                the single file
/// ```
///
/// The single file is made from the manifest, so that a developer who takes the manifest elsewhere, such as to Flathub,
/// takes one that worked.
extension LinuxElfFolder {
    /// The remote from which an installation of the single file gets GNOME's runtime.
    static let runtimeRepository = "https://dl.flathub.org/repo/flathub.flatpakrepo"

    /// The manifest's file name.
    var flatpakManifestName: String {
        profile.appID + ".yml"
    }

    /// Warnings about what the Flatpak leaves out.
    var flatpakWarnings: [String] {
        guard let flatpak = options.flatpak else {
            return []
        }
        var warnings: [String] = []
        if flatpak.metaInfo == nil {
            warnings.append("""
            \(profile.name) makes a Flatpak without MetaInfo, an AppStream file that describes the application, which \
            stores show and Flathub requires
            """)
        }
        for (index, type) in profile.documentTypes.enumerated()
            where !type.isDeclared && type.hicolorIcon(path: "") != nil {
            warnings.append("""
            \(profile.name).DocumentTypes[\(index)].FreeDesktopIcon is left out of the Flatpak, which can't give an \
            icon to a type that the system declares
            """)
        }
        return warnings
    }

    /// Checks, before building, that Flatpak takes the profile's `AppID` and that what `flatpak-builder` needs is
    /// installed.
    ///
    /// - Parameter toolbox: Resolved CLI tools.
    /// - Throws: ``BundlerError`` if it doesn't, or if something is missing.
    func checkFlatpak(toolbox: Toolbox) throws(BundlerError) {
        guard let flatpak = options.flatpak else {
            return
        }
        try LinuxFlatpakOptions.checkAppID(profile.appID, key: "\(profile.name).AppID")
        guard flatpak.fileName != nil else {
            return
        }
        let tool = toolbox.path(of: .flatpak)
        var missing: [String] = []
        for runtime in flatpak.runtimes where try !Subprocess.complete(tool, ["info", runtime]).succeeded {
            missing.append(runtime)
        }
        guard missing.isEmpty else {
            throw BundlerError("""
            \(profile.name).\(FormatKey.linuxElfFolder.rawValue).Flatpak.FileName needs GNOME's runtime and its SDK, \
            which aren't installed: flatpak install flathub \(missing.joined(separator: " "))
            """)
        }
        if flatpak.metaInfo != nil,
           try !Subprocess.complete(toolbox.path(of: .appstreamcli), ["compose", "--help"]).succeeded {
            throw BundlerError("""
            \(profile.name).\(FormatKey.linuxElfFolder.rawValue).Flatpak.MetaInfo needs appstreamcli compose: install \
            your distribution's package of it, such as appstream-compose
            """)
        }
    }

    /// Finishes the tree at `root`, writes the manifest beside it and, when the profile names one, makes the single
    /// file.
    ///
    /// - Parameters:
    ///   - flatpak: The Flatpak's options.
    ///   - executableName: Executable file name.
    ///   - root: The tree of `/app`, with the program, the icons and the rest in it.
    ///   - directory: The directory for the manifest and the single file.
    ///   - context: Build outputs and package metadata.
    /// - Throws: ``BundlerError`` if a file can't be written, or a tool fails.
    func finish(
        _ flatpak: LinuxFlatpakOptions,
        executableName: String,
        root: String,
        in directory: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        let programs = root.appendingPathComponent("bin")
        try FileSystem.createDirectory(programs)
        try FileSystem.link(
            programs.appendingPathComponent(executableName),
            to: "../lib/\(profile.appID)/\(executableName)"
        )
        if let metaInfo = flatpak.metaInfo {
            let descriptions = root.appendingPathComponents(["share", "metainfo"])
            try FileSystem.createDirectory(descriptions)
            let path = descriptions.appendingPathComponent(profile.appID + ".metainfo.xml")
            try FileSystem.copy(resolve(metaInfo), to: path)
        }
        let manifest = directory.appendingPathComponent(flatpakManifestName)
        try FileSystem.write(Data(flatpakManifest(flatpak, executableName: executableName).utf8), to: manifest)
        context.report(.progress("Wrote the manifest \(flatpakManifestName), which installs \(profile.appID)/"))
        if let fileName = flatpak.fileName {
            try makeFlatpak(
                flatpak,
                from: manifest,
                at: directory.appendingPathComponent(fileName),
                context: context
            )
        }
    }

    // MARK: The manifest

    /// Generates the manifest that `flatpak-builder` reads.
    ///
    /// The files are ready to run, so its only module copies them, without the changes that `flatpak-builder` makes to
    /// binaries that it built: the profile's `DebugSymbols` has already said what becomes of the symbols.
    ///
    /// They were built on this system, against its C library, and one newer than the runtime's would stop the
    /// application as it starts. The module's last command looks for that where the runtime's libraries are.
    ///
    /// - Parameters:
    ///   - flatpak: The Flatpak's options.
    ///   - executableName: Executable file name.
    /// - Returns: The manifest's YAML.
    func flatpakManifest(_ flatpak: LinuxFlatpakOptions, executableName: String) -> String {
        let executable = Self.shellQuoted("/app/lib/\(profile.appID)/\(executableName)")
        let check = """
        if ldd \(executable) 2>&1 | grep 'not found'; then echo 'org.gnome.Platform \(flatpak.runtimeVersion) lacks \
        the libraries above, or has older ones than the system that built the application' >&2; exit 1; fi
        """
        let finishArguments = flatpak.allFinishArguments.map { "  - \(Self.yamlQuoted($0))\n" }.joined()
        return """
        # The manifest of the Flatpak, which sd-cli bundle wrote. To make and install it:
        # flatpak-builder --user --install --force-clean Build \(flatpakManifestName)
        id: \(Self.yamlQuoted(profile.appID))
        branch: \(Self.yamlQuoted(flatpak.branch))
        runtime: org.gnome.Platform
        runtime-version: \(Self.yamlQuoted(flatpak.runtimeVersion))
        sdk: org.gnome.Sdk
        command: \(Self.yamlQuoted(executableName))
        finish-args:
        \(finishArguments)build-options:
          strip: false
          no-debuginfo: true
        modules:
          - name: application
            buildsystem: simple
            build-commands:
              - cp -a . /app
              - \(Self.yamlQuoted(check))
            sources:
              - type: dir
                path: \(Self.yamlQuoted(profile.appID))
        
        """
    }

    /// Quotes `text`, of a single line, as a YAML string.
    static func yamlQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// Quotes `text` as one word of a shell's command.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: The single file

    /// Builds the manifest into a repository in the temporary directory, and makes the single file from it.
    ///
    /// - Parameters:
    ///   - flatpak: The Flatpak's options.
    ///   - manifest: Absolute path to the manifest.
    ///   - path: Where to write the file.
    ///   - context: Build outputs and package metadata.
    /// - Throws: ``BundlerError`` if a tool fails.
    private func makeFlatpak(
        _ flatpak: LinuxFlatpakOptions,
        from manifest: String,
        at path: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        let work = context.temporaryDirectory.appendingPathComponent("Flatpak")
        try FileSystem.createDirectory(work)
        context.report(.progress("Making \(path.fileName) with flatpak-builder"))
        // What it says of a failed command goes to its standard output.
        try Subprocess.run(
            context.toolbox.path(of: .flatpakBuilder),
            Self.builderArguments(manifest: manifest, work: work),
            showsOutput: context.showsToolOutput
        )
        try Subprocess.run(
            context.toolbox.path(of: .flatpak),
            Self.bundleArguments(work: work, file: path, appID: profile.appID, branch: flatpak.branch)
        )
        context.report(.progress("Made \(path.fileName)"))
    }

    /// `flatpak-builder`'s arguments to build `manifest` into a repository in the directory `work`.
    ///
    /// Its state is thrown away with `work`, so it needs no FUSE file system to protect it.
    static func builderArguments(manifest: String, work: String) -> [String] {
        [
            "--force-clean",
            "--disable-rofiles-fuse",
            "--state-dir=\(work.appendingPathComponent("State"))",
            "--repo=\(work.appendingPathComponent("Repository"))",
            work.appendingPathComponent("Build"),
            manifest,
        ]
    }

    /// `flatpak`'s arguments to make the single file `file` from the repository in the directory `work`.
    static func bundleArguments(work: String, file: String, appID: String, branch: String) -> [String] {
        [
            "build-bundle",
            "--runtime-repo=\(runtimeRepository)",
            work.appendingPathComponent("Repository"),
            file,
            appID,
            branch,
        ]
    }
}

// MARK: - LinuxFlatpakOptions + tools

extension LinuxFlatpakOptions {
    /// GNOME's runtime and its SDK, with which `flatpak-builder` works, by the names that `flatpak` takes.
    var runtimes: [String] {
        ["org.gnome.Platform//\(runtimeVersion)", "org.gnome.Sdk//\(runtimeVersion)"]
    }

    /// The tools that the single file needs; the manifest alone needs none.
    var requiredTools: [Tool] {
        guard fileName != nil else {
            return []
        }
        return [.flatpak, .flatpakBuilder] + (metaInfo == nil ? [] : [.appstreamcli])
    }
}
