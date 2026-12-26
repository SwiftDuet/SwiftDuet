@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// `LinuxElfFolder.Flatpak`: its rules, the manifest, the files that it installs and the arguments of the tools.
struct LinuxFlatpakTests {
    /// The format of a profile with the given lines in its `Flatpak` and in its `LinuxElfFolder`.
    ///
    /// - Parameters:
    ///   - flatpak: The keys of `Flatpak`, in YAML's flow style.
    ///   - folder: Other keys of `LinuxElfFolder`, in YAML's flow style.
    ///   - appID: The profile's `AppID`.
    ///   - types: The elements of `DocumentTypes`, in YAML's flow style.
    ///   - directory: The configuration file's directory.
    private func format(
        _ flatpak: String = "",
        folder: String = "",
        appID: String = "org.example.App",
        types: String = "",
        directory: String = "/Package"
    ) throws(BundlerError) -> LinuxElfFolder {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Linux:
          AppID: \(appID)
          Name: Example
          Version: "1.2.3"
          DocumentTypes: [\(types)]
          LinuxElfFolder: { Flatpak: { \(flatpak) }\(folder.isEmpty ? "" : ", ")\(folder) }
        """, file: "Distribute.yaml")).profile(named: "Linux", warnings: &warnings)
        guard case let .linuxElfFolder(options) = profile.format else {
            throw BundlerError("the format isn't LinuxElfFolder")
        }
        return LinuxElfFolder(profile: profile, options: options, configurationDirectory: directory)
    }

    /// The error a closure throws, or `nil`.
    private func error(_ body: () throws(BundlerError) -> some Any) -> String? {
        do {
            _ = try body()
            return nil
        }
        catch {
            return error.message
        }
    }

    // MARK: Options

    @Test func `Without keys, only the manifest is made, with GNOME's runtime and what a window needs`() throws {
        let format = try format()
        let options = try #require(format.options.flatpak)
        #expect(options.fileName == nil)
        #expect(options.runtimeVersion == LinuxFlatpakOptions.defaultRuntimeVersion)
        #expect(options.branch == "stable")
        #expect(options.allFinishArguments
            == ["--share=ipc", "--socket=wayland", "--socket=fallback-x11", "--device=dri"])
        #expect(format.requiredTools == [.ldd])
        let product = PackageGraph.Product(name: "App", isExecutable: true, targets: [])
        #expect(format.outputMarker(for: product) == "org.example.App.yml")
        #expect(format.archive == nil)
    }

    @Test func `What the output directory already has with the Flatpak's names isn't replaced without force`() throws {
        #expect(try format().replacedOutputs == ["org.example.App"])
        #expect(try format("FileName: App.flatpak").replacedOutputs == ["org.example.App", "App.flatpak"])
    }

    @Test func `Permissions come before FinishArguments, and each argument once`() throws {
        let options = try format("""
        Permissions: [StatusItems, Network, Audio], \
        FinishArguments: [--filesystem=xdg-download, --share=network, --nosocket=fallback-x11]
        """).options.flatpak
        #expect(options?.allFinishArguments.dropFirst(4) == [
            "--talk-name=org.kde.StatusNotifierWatcher",
            "--share=network",
            "--socket=pulseaudio",
            "--filesystem=xdg-download",
            "--nosocket=fallback-x11",
        ])
    }

    @Test func `Only the single file needs Flatpak's tools, and MetaInfo AppStream's`() throws {
        #expect(try format("MetaInfo: App.xml").requiredTools == [.ldd])
        #expect(try format("FileName: App.flatpak").requiredTools == [.ldd, .flatpak, .flatpakBuilder])
        #expect(try format("FileName: App.flatpak, MetaInfo: App.xml").requiredTools
            == [.ldd, .flatpak, .flatpakBuilder, .appstreamcli])
        #expect(try format("MetaInfo: App.xml").namedFiles.map(\.key) == ["LinuxElfFolder.Flatpak.MetaInfo"])
    }

    @Test func `Values that Flatpak wouldn't take are errors when the profile is read`() {
        let path = "Linux.LinuxElfFolder.Flatpak"
        #expect(error { () throws(BundlerError) in try format("FileName: App.zip") }
            == "\(path).FileName is App.zip, which must end in .flatpak")
        #expect(error { () throws(BundlerError) in try format("FileName: Out/App.flatpak") }
            == "\(path).FileName must be a file's name, without /")
        #expect(error { () throws(BundlerError) in try format("Branch: .beta") }?
            .hasPrefix("\(path).Branch is \".beta\"") == true)
        #expect(error { () throws(BundlerError) in try format("RuntimeVersion: 5 1") }?
            .hasPrefix("\(path).RuntimeVersion is \"5 1\"") == true)
        #expect(error { () throws(BundlerError) in try format("FinishArguments: [share=network]") }?
            .hasPrefix("\(path).FinishArguments has \"share=network\"") == true)
        #expect(error { () throws(BundlerError) in try format("Permissions: [Camera]") } != nil)
    }

    @Test func `A version without quotes is read as it's written`() throws {
        #expect(try format("RuntimeVersion: 50").options.flatpak?.runtimeVersion == "50")
    }

    @Test func `Packaging must give the sandbox Swift's libraries, and a Flatpak goes in no archive`() throws {
        #expect(try format(folder: "Packaging: static").options.flatpak != nil)
        for folder in [
            "Packaging: system",
            "Packaging: wrappe",
            "TapeArchive: { FileName: App.tar }",
        ] {
            #expect(error { () throws(BundlerError) in try format(folder: folder) }?
                .hasPrefix("Linux.LinuxElfFolder has Flatpak and ") == true)
        }
    }

    @Test(arguments: ["org.example.App", "org.example.my-app", "_a.b.C1"])
    func `An identifier that Flatpak takes`(appID: String) {
        #expect(error { () throws(BundlerError) in
            try LinuxFlatpakOptions.checkAppID(appID, key: "Linux.AppID")
        } == nil)
    }

    @Test(arguments: ["example.App", "org.my-company.App", "org.example.1App", "org..App", "org.example.Aplicação"])
    func `An identifier that Flatpak doesn't take stops the bundler before it builds`(appID: String) throws {
        let format = try format(appID: appID)
        #expect(error { () throws(BundlerError) in
            try format.checkBeforeBuilding(toolbox: Toolbox(finding: []), version: AppVersion("1.0.0"))
        }?.hasPrefix("Linux.AppID is \(appID), which can't identify a Flatpak") == true)
    }

    @Test func `A folder named Linux is no problem inside a Flatpak`() throws {
        #expect(try format().folderWarnings(output: "/Distributables/Linux").isEmpty)
    }

    // MARK: Documents

    @Test func `The documents' icons have names that Flatpak shows to the desktop`() throws {
        let format = try format("MetaInfo: App.xml", types: """
        { Name: Drawing, Extensions: [draw], MIMEType: application/x-draw, Declaration: Exported, \
        FreeDesktopIcon: Draw.svg }
        """)
        #expect(format.warnings.isEmpty)
        #expect(format.icons.map(\.name) == ["org.example.App", "org.example.App.application-x-draw"])
        #expect(DocumentType.sharedMIMEInfo(
            for: format.profile.documentTypes,
            iconPrefix: format.documentIconPrefix
        )?.contains("<generic-icon name=\"org.example.App.application-x-draw\"/>") == true)
    }

    @Test func `The icon of a type that the system declares is left out, with a warning`() throws {
        let format = try format("MetaInfo: App.xml", types: """
        { Name: Image, Extensions: [png], MIMEType: image/png, Declaration: System, FreeDesktopIcon: Image.svg }
        """)
        #expect(format.icons.map(\.name) == ["org.example.App"])
        #expect(format.warnings.count == 1)
        #expect(format.warnings.first?.hasPrefix("Linux.DocumentTypes[0].FreeDesktopIcon is left out") == true)
    }

    @Test func `Without MetaInfo there's a warning, and outside a Flatpak none`() throws {
        #expect(try format().warnings.count == 1)
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Linux: { AppID: a.b, Name: Example, Version: 1.2.3, LinuxElfFolder: {} }
        """, file: "Distribute.yaml")).profile(named: "Linux", warnings: &warnings)
        guard case let .linuxElfFolder(options) = profile.format else {
            throw BundlerError("the format isn't LinuxElfFolder")
        }
        let folder = LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/")
        #expect(folder.warnings.isEmpty)
        #expect(folder.documentIconPrefix.isEmpty)
        // Its identifier is one that Flatpak wouldn't take.
        try folder.checkBeforeBuilding(toolbox: Toolbox(finding: []), version: AppVersion("1.0.0"))
    }

    @Test func `The desktop matches the windows with the identifier, which SwiftDuet gives them in a Flatpak`() throws {
        let format = try format(folder: "ExecutableName: example")
        let entry = try LinuxElfFolder.desktopEntry(
            profile: format.profile,
            options: format.options,
            version: AppVersion("1.2.3"),
            executableName: "example"
        )
        #expect(entry.contains("\nStartupWMClass=org.example.App\n"))
        #expect(entry.contains("\nExec=example\n"))
    }

    // MARK: The manifest

    @Test func `The manifest is YAML that copies the files and checks the libraries`() throws {
        let format = try format("Branch: beta, RuntimeVersion: \"50\", Permissions: [Network]")
        let text = try format.flatpakManifest(#require(format.options.flatpak), executableName: "it's an app")
        let manifest = try ConfigMapping.parsing(yaml: text, file: "org.example.App.yml")
        #expect(manifest["id"]?.text == "org.example.App")
        #expect(manifest["branch"]?.text == "beta")
        #expect(manifest["runtime"]?.text == "org.gnome.Platform")
        // As a number, a version such as 3.30 would lose its zero.
        #expect(manifest["runtime-version"] == .scalar(ConfigScalar("50", kind: .string)))
        #expect(manifest["sdk"]?.text == "org.gnome.Sdk")
        #expect(manifest["command"]?.text == "it's an app")
        #expect(manifest["finish-args"]?.texts?.last == "--share=network")
        #expect(manifest["build-options"]?.mapping?["strip"]?.bool == false)
        #expect(manifest["build-options"]?.mapping?["no-debuginfo"]?.bool == true)
        guard case let .sequence(modules) = manifest["modules"], let module = modules.first?.mapping,
              case let .sequence(sources) = module["sources"] else {
            Issue.record("the manifest has no module with sources")
            return
        }
        #expect(sources.first?.mapping?["type"]?.text == "dir")
        #expect(sources.first?.mapping?["path"]?.text == "org.example.App")
        let commands = try #require(module["build-commands"]?.texts)
        #expect(commands.first == "cp -a . /app")
        #expect(commands.last?.hasPrefix(#"if ldd '/app/lib/org.example.App/it'\''s an app' 2>&1 | grep"#) == true)
    }

    // MARK: The tools

    @Test func `The tools work in the temporary directory, and only the single file leaves it`() {
        #expect(LinuxElfFolder.builderArguments(manifest: "/Out/org.example.App.yml", work: "/T") == [
            "--force-clean",
            "--disable-rofiles-fuse",
            "--state-dir=/T/State",
            "--repo=/T/Repository",
            "/T/Build",
            "/Out/org.example.App.yml",
        ])
        #expect(LinuxElfFolder.bundleArguments(
            work: "/T",
            file: "/Out/App.flatpak",
            appID: "org.example.App",
            branch: "stable"
        ) == [
            "build-bundle",
            "--runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo",
            "/T/Repository",
            "/Out/App.flatpak",
            "org.example.App",
            "stable",
        ])
    }

    // MARK: The files

    #if os(Linux)
        /// Assembles `format` in `root/Out`, with a program of the system in the place of the one that is built.
        private func assemble(_ format: LinuxElfFolder, in root: String) throws {
            for directory in ["Build", "Work"] {
                try FileSystem.createDirectory(root.appendingPathComponent(directory))
            }
            try FileSystem.copy(
                FileSystem.resolvingSymlinks("/usr/bin/env"),
                to: root.appendingPathComponents(["Build", "App"])
            )
            let product = PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])
            let context = try AssemblyContext(
                package: PackageGraph(
                    name: "App",
                    minimumMacOSVersion: nil,
                    products: [product],
                    targets: [PackageGraph.Target(name: "App", targetDependencies: [], productDependencies: [])],
                    dependencies: []
                ),
                product: product,
                binDirectory: root.appendingPathComponent("Build"),
                version: AppVersion("1.2.3"),
                toolbox: Toolbox(finding: [.swift, .ldd]),
                temporaryDirectory: root.appendingPathComponent("Work"),
                outputDirectory: root.appendingPathComponent("Out"),
                sandboxArguments: [],
                report: { _ in }
            )
            try format.assemble(context, at: root.appendingPathComponent("Out"))
        }

        @Test func `The files are where Flatpak looks for them, and those of an earlier one are gone`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            try FileSystem.write(Data("<svg/>".utf8), to: root.appendingPathComponent("Icon.svg"))
            try FileSystem.write(Data("<component/>".utf8), to: root.appendingPathComponent("App.xml"))
            let stale = root.appendingPathComponents(["Out", "org.example.App", "lib"])
            try FileSystem.createDirectory(stale)
            try FileSystem.write(Data(), to: stale.appendingPathComponent("libOld.so"))
            let other = root.appendingPathComponents(["Out", "Notes.txt"])
            try FileSystem.write(Data(), to: other)

            let format = try format(
                "MetaInfo: App.xml",
                folder: "FreeDesktopIcon: Icon.svg, ExecutableName: example",
                types: """
                { Name: Drawing, Extensions: [draw], MIMEType: application/x-draw, Declaration: Exported, \
                FreeDesktopIcon: Icon.svg }
                """,
                directory: root
            )
            try assemble(format, in: root)

            #expect(try FileSystem.files(below: root.appendingPathComponent("Out")) == [
                "Notes.txt",
                "org.example.App.yml",
                "org.example.App/bin/example",
                "org.example.App/lib/org.example.App/example",
                "org.example.App/share/applications/org.example.App.desktop",
                "org.example.App/share/icons/hicolor/scalable/apps/org.example.App.svg",
                "org.example.App/share/icons/hicolor/scalable/mimetypes/org.example.App.application-x-draw.svg",
                "org.example.App/share/metainfo/org.example.App.metainfo.xml",
                "org.example.App/share/mime/packages/org.example.App.xml",
            ])
            let link = root.appendingPathComponents(["Out", "org.example.App", "bin", "example"])
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link)
                == "../lib/org.example.App/example")
            #expect(FileManager.default.isExecutableFile(atPath: link))
        }
    #endif
}
