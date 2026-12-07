@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// The `LinuxElfFolder` format: its options, its `.desktop` file, `install.sh` and the libraries it copies.
struct LinuxElfFolderTests {
    /// A profile and its options, from a configuration file's text.
    private func profile(_ yaml: String) throws(BundlerError) -> (Profile, LinuxElfFolderOptions) {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "Linux", warnings: &warnings)
        guard case let .linuxElfFolder(options) = profile.format else {
            throw BundlerError("the format isn't LinuxElfFolder")
        }
        return (profile, options)
    }

    /// A profile `Linux` with the given lines, indented by four spaces, in its `LinuxElfFolder`.
    private func profile(folder lines: String, icon: Bool = true) throws(BundlerError)
    -> (Profile, LinuxElfFolderOptions) {
        try profile("""
        Linux:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
        \(icon ? "  Icon: Icon.png" : "")
          LinuxElfFolder:\(lines.isEmpty ? " {}" : "\n" + lines)
        """)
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

    @Test func `Packaging is copy by default, and the build always has the run-path $ORIGIN`() throws {
        let (profile, options) = try profile(folder: "")
        #expect(options.packaging == .copy)
        let format = LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.buildArguments == ["-Xlinker", "-rpath=$ORIGIN"])
        #expect(format.requiredTools == [.ldd, .magick])
        #expect(format.destination(in: "/Out") == "/Out")
        let product = PackageGraph.Product(name: "App", isExecutable: true, targets: [])
        #expect(format.outputMarker(for: product) == "org.example.app.desktop")
        #expect(format.namedFiles.map(\.path) == ["Icon.png"])
        #expect(format.resolve("Icon.png") == "/Package/Icon.png")
    }

    @Test func `Packaging static links Swift's libraries into the executable`() throws {
        let (profile, options) = try profile(folder: "    Packaging: static", icon: false)
        let format = LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.buildArguments == ["-Xlinker", "-rpath=$ORIGIN", "--static-swift-stdlib"])
        #expect(format.requiredTools == [.ldd])
        #expect(format.warnings.isEmpty)
    }

    @Test func `Packaging wrappe links Swift's libraries dynamically, and needs wrappe and sha256sum`() throws {
        let (profile, options) = try profile(folder: "    Packaging: wrappe")
        let format = LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.buildArguments == ["-Xlinker", "-rpath=$ORIGIN"])
        #expect(format.requiredTools == [.ldd, .magick, .wrappe, .sha256sum])
        #expect(options.packaging.copiesSwiftLibraries)
        #expect(options.wrappeCompressionLevel == 22)
    }

    @Test func `WrappeCompressionLevel is the highest by default, and from 0 to 22`() throws {
        #expect(try profile(folder: "    WrappeCompressionLevel: 0").1.wrappeCompressionLevel == 0)
        #expect(try profile(folder: "    WrappeCompressionLevel: 19").1.wrappeCompressionLevel == 19)
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    WrappeCompressionLevel: 23")
        } == "Linux.LinuxElfFolder.WrappeCompressionLevel must be from 0 to 22")
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    WrappeCompressionLevel: -1")
        } != nil)
    }

    @Test func `DesktopEntry's keys and values are checked when the profile is read`() {
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    DesktopEntry: { \"Bad Key\": x }")
        }?.contains("Linux.LinuxElfFolder.DesktopEntry.Bad Key isn't a key a .desktop file can have") == true)
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    DesktopEntry: { Nested: { A: b } }")
        } == "Linux.LinuxElfFolder.DesktopEntry.Nested must be a string, a number, a Boolean or a list of them")
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    DesktopEntry: { Empty: }")
        } == "Linux.LinuxElfFolder.DesktopEntry.Empty must be a string, a number, a Boolean or a list of them")
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    ExecutableName: bin/app")
        } == "Linux.LinuxElfFolder.ExecutableName must be a file's name, without /")
    }

    @Test func `A key may have a locale in brackets`() {
        #expect(DesktopEntry.isValidKey("Comment"))
        #expect(DesktopEntry.isValidKey("X-GNOME-UsesNotifications"))
        #expect(DesktopEntry.isValidKey("Comment[pt_BR]"))
        #expect(DesktopEntry.isValidKey("Name[sr@latin]"))
        #expect(!DesktopEntry.isValidKey("Comment[]"))
        #expect(!DesktopEntry.isValidKey("Comment[pt"))
        #expect(!DesktopEntry.isValidKey("[pt]"))
        #expect(!DesktopEntry.isValidKey("Não"))
        #expect(!DesktopEntry.isValidKey("A_B"))
    }

    // MARK: The .desktop file

    @Test func `The desktop entry has sdbundler's keys, and DesktopEntry's over them`() throws {
        let (profile, options) = try profile(folder: """
            Categories: [Utility, Development]
            DesktopEntry:
              Exec: example %F
              Comment[pt]: "Um exemplo; com\\ttabulação"
              MimeType: [text/plain, "a;b"]
              StartupNotify: true
              X-Count: 3
        """)
        let text = try LinuxElfFolder.desktopEntry(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3-beta", git: Unused()),
            executableName: "example"
        )
        #expect(text == """
        [Desktop Entry]
        Type=Application
        Name=Example
        Exec=example %F
        Icon=org.example.app
        Terminal=false
        Categories=Utility;Development;
        StartupWMClass=example
        X-AppVersion=1.2.3-beta
        Comment[pt]=Um exemplo; com\\ttabulação
        MimeType=text/plain;a\\;b;
        StartupNotify=true
        X-Count=3
        
        """)
    }

    @Test func `Without Icon or Categories, the desktop entry leaves them out`() throws {
        let (profile, options) = try profile(folder: "", icon: false)
        let text = try LinuxElfFolder.desktopEntry(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3", git: Unused()),
            executableName: "Example App"
        )
        #expect(text == """
        [Desktop Entry]
        Type=Application
        Name=Example
        Exec="Example App"
        Terminal=false
        StartupWMClass=Example App
        X-AppVersion=1.2.3
        
        """)
    }

    @Test func `Strings are escaped as the specification says`() {
        #expect(DesktopEntry.escape(" a\\b\nc\td\re") == #"\sa\\b\nc\td\re"#)
        #expect(DesktopEntry.list(["a;b", "c"]) == #"a\;b;c;"#)
    }

    @Test func `An argument of Exec is quoted only when it needs to be`() {
        #expect(DesktopEntry.execArgument("example") == "example")
        #expect(DesktopEntry.execArgument("/opt/100%/app") == "/opt/100%%/app")
        #expect(DesktopEntry.execArgument("/opt/My App") == #""/opt/My App""#)
        #expect(DesktopEntry.execArgument(#"/opt/a"b$c`d\e"#) == #""/opt/a\"b\$c\`d\\e""#)
        // The file's escapes go over Exec's: a backslash is written twice.
        #expect(DesktopEntry.escape(DesktopEntry.execArgument("/opt/$x")) == #""/opt/\\$x""#)
    }

    // MARK: install.sh

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/bin/sh"), "install.sh needs a POSIX shell"))
    func `install.sh installs the folder, the desktop entry with an absolute Exec, and the icons`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let (profile, options) = try profile(folder: "    DesktopEntry: { Exec: '\"My App\" %F' }")
        let executableName = "My App"

        let folder = root.appendingPathComponents(["Out", "Example"])
        let icons = folder.appendingPathComponents(["icons", "hicolor", "16x16", "apps"])
        try FileSystem.createDirectory(icons)
        try FileSystem.write(Data("icon".utf8), to: icons.appendingPathComponent("org.example.app.png"))
        try FileSystem.write(Data("#!/bin/sh\n".utf8), to: folder.appendingPathComponent(executableName))
        try FileSystem.makeExecutable(folder.appendingPathComponent(executableName))
        let entry = try LinuxElfFolder.desktopEntry(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3", git: Unused()),
            executableName: executableName
        )
        try FileSystem.write(Data(entry.utf8), to: folder.appendingPathComponent("org.example.app.desktop"))
        let script = folder.appendingPathComponent("install.sh")
        try FileSystem.write(
            Data(LinuxElfFolder.installScript(profile: profile, executableName: executableName).utf8),
            to: script
        )

        let home = root.appendingPathComponent("Home$1")
        let data = home.appendingPathComponents([".local", "share"])
        let output = try Subprocess.run(
            "/bin/sh",
            [script],
            in: root,
            environment: ["HOME": home, "XDG_DATA_HOME": data, "PATH": "/usr/bin:/bin"]
        )
        let target = home.appendingPathComponents([".local", "opt", "org.example.app"])
        #expect(output == "Installed Example in \(target)\n")
        #expect(FileManager.default.isExecutableFile(atPath: target.appendingPathComponent(executableName)))
        #expect(FileSystem.exists(
            data.appendingPathComponents(["icons", "hicolor", "16x16", "apps", "org.example.app.png"])
        ))

        let installed = try String(
            contentsOfFile: data.appendingPathComponents(["applications", "org.example.app.desktop"]),
            encoding: .utf8
        )
        let exec = installed.split(separator: "\n").first { $0.hasPrefix("Exec=") }
        let quoted = target.replacingOccurrences(of: "$", with: #"\\$"#)
        #expect(exec.map(String.init) == "Exec=\"\(quoted)/My App\" %F")
        #expect(installed.replacingOccurrences(of: String(exec ?? ""), with: "") == entry.replacingOccurrences(
            of: #"Exec="My App" %F"#,
            with: ""
        ))
    }

    @Test func `A text in single quotes keeps its quotes for the shell`() {
        #expect(LinuxElfFolder.shellQuoted("it's") == #"'it'\''s'"#)
    }

    // MARK: Libraries

    /// The output of `ldd` for an executable of the build, abridged.
    private let lddOutput = """
    \tlinux-vdso.so.1 (0x0000ffff9aada000)
    \tlibModel.so => /Build/release/libModel.so (0x0000ffff9a3a0000)
    \tlibswiftCore.so => /Toolchain/usr/lib/swift/linux/libswiftCore.so (0x0000ffff9a3a0000)
    \tlibFoundation.so => /Toolchain/usr/lib/swift/linux/libFoundation.so (0x0000ffff99990000)
    \tlibgtk-4.so.1 => /usr/lib/aarch64-linux-gnu/libgtk-4.so.1 (0x0000ffff98e90000)
    \tlibc.so.6 => /usr/lib/aarch64-linux-gnu/libc.so.6 (0x0000ffff98e90000)
    \t/lib/ld-linux-aarch64.so.1 (0x0000ffff9aa90000)
    \tlibCharts.so => /Build/release/PackageFrameworks/libCharts.so (0x0000ffff98b80000)
    \tlibGone.so => not found
    \tlibswiftCore.so => /Toolchain/usr/lib/swift/linux/libswiftCore.so (0x0000ffff9a3a0000)
    """

    @Test func `ldd's output gives each library's name and path, or none if it isn't found`() {
        let libraries = LinuxElfFolder.linkedLibraries(inLDDOutput: lddOutput)
        #expect(libraries.map(\.name) == [
            "libModel.so",
            "libswiftCore.so",
            "libFoundation.so",
            "libgtk-4.so.1",
            "libc.so.6",
            "libCharts.so",
            "libGone.so",
            "libswiftCore.so",
        ])
        #expect(libraries[0].path == "/Build/release/libModel.so")
        #expect(libraries[6].path == nil)
    }

    @Test func `The build's libraries are copied, and Swift's unless they come with the system`() {
        let libraries = LinuxElfFolder.linkedLibraries(inLDDOutput: lddOutput)
        func select(_ packaging: Packaging) -> (copied: [String], missing: [String]) {
            let selection = LinuxElfFolder.selectLibraries(
                libraries,
                binDirectory: "/Build/release",
                runtimeDirectory: "/Toolchain/usr/lib/swift/linux",
                copiesSwiftLibraries: packaging.copiesSwiftLibraries
            )
            return (selection.copied.map(\.name), selection.missing)
        }
        #expect(select(.copy).copied == ["libModel.so", "libswiftCore.so", "libFoundation.so", "libCharts.so"])
        #expect(select(.copy).missing == ["libGone.so"])
        #expect(select(.system).copied == ["libModel.so", "libCharts.so"])
        #expect(select(.wrappe).copied == ["libModel.so", "libswiftCore.so", "libFoundation.so", "libCharts.so"])
    }

    @Test func `A directory that only starts like the build's isn't the build's`() {
        let selection = LinuxElfFolder.selectLibraries(
            [LinuxElfFolder.LinkedLibrary(name: "libX.so", path: "/Build/release-other/libX.so")],
            binDirectory: "/Build/release",
            runtimeDirectory: "/Toolchain",
            copiesSwiftLibraries: true
        )
        #expect(selection.copied.isEmpty)
    }
}

/// The repository of a version without macros, which is never read.
private struct Unused: GitRepository {
    func latestTag() throws(BundlerError) -> String {
        throw BundlerError("no repository")
    }

    func shortCommitHash() throws(BundlerError) -> String {
        throw BundlerError("no repository")
    }
}
