@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// The `LinuxElfFolder` format: its options, its `.desktop` file and the libraries it copies.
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

    // MARK: Icons

    @Test func `FreeDesktopIcon is read, and only hicolor's sizes are allowed`() throws {
        let (_, options) = try profile(folder: """
            FreeDesktopIcon:
              SVGIcon: Icons/App.svg
              PNGIcons:
                16: Icons/App-16.png
                512: Icons/App-512.png
        """)
        #expect(options.svgIcon == "Icons/App.svg")
        #expect(options.pngIcons == [16: "Icons/App-16.png", 512: "Icons/App-512.png"])
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    FreeDesktopIcon: { PNGIcons: { 20: a.png } }")
        } == """
        Linux.LinuxElfFolder.FreeDesktopIcon.PNGIcons.20 must be a size in pixels that hicolor has: \
        16, 22, 24, 32, 36, 48, 64, 72, 96, 128, 192, 256, 512
        """)
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    FreeDesktopIcon: { PNGIcons: { 32: [a.png] } }")
        } == "Linux.LinuxElfFolder.FreeDesktopIcon.PNGIcons.32 must be the path of a PNG of 32 by 32 pixels")
    }

    @Test func `Icon makes only the standard sizes PNGIcons doesn't give, and isn't needed when it gives them all`(
    ) throws {
        let (profile, options) = try profile(folder: """
            FreeDesktopIcon:
              SVGIcon: App.svg
              PNGIcons: { 16: App-16.png, 22: App-22.png, 32: App-32.png }
        """)
        let format = LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.icons.map(\.madeSizes) == [[24, 48, 64, 128, 256, 512]])
        #expect(format.requiredTools == [.ldd, .magick])
        #expect(format.namedFiles.map(\.key) == [
            "Icon",
            "LinuxElfFolder.FreeDesktopIcon",
            "LinuxElfFolder.FreeDesktopIcon.PNGIcons.16",
            "LinuxElfFolder.FreeDesktopIcon.PNGIcons.22",
            "LinuxElfFolder.FreeDesktopIcon.PNGIcons.32",
        ])

        let all = HicolorIcon.standardSizes.map { "        \($0): App-\($0).png" }.joined(separator: "\n")
        let (fullProfile, fullOptions) = try self.profile(folder: "    FreeDesktopIcon:\n      PNGIcons:\n" + all)
        let full = LinuxElfFolder(profile: fullProfile, options: fullOptions, configurationDirectory: "/Package")
        #expect(full.icons.map(\.madeSizes) == [[]])
        #expect(full.requiredTools == [.ldd])
        #expect(!full.namedFiles.map(\.key).contains("Icon"))
    }

    @Test func `The desktop entry names the icon when there's only FreeDesktopIcon`() throws {
        for lines in ["    FreeDesktopIcon: App.svg", "    FreeDesktopIcon: { PNGIcons: { 48: App-48.png } }"] {
            let (profile, options) = try profile(folder: lines, icon: false)
            let text = try LinuxElfFolder.desktopEntry(
                profile: profile,
                options: options,
                version: AppVersion("1.2.3"),
                executableName: "example"
            )
            #expect(text.contains("\nIcon=org.example.app\n"))
        }
    }

    /// The first bytes of a PNG of `width` by `height` pixels: its signature and its IHDR chunk.
    private func pngHeader(width: Int, height: Int) -> [UInt8] {
        func number(_ value: Int) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        }
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + number(13) + Array("IHDR".utf8)
            + number(width) + number(height) + [8, 6, 0, 0, 0]
    }

    @Test func `A PNG's width and height come from its IHDR chunk`() {
        #expect(LinuxElfFolder.pngDimensions(pngHeader(width: 48, height: 300))! == (48, 300))
        #expect(LinuxElfFolder.pngDimensions(Array("<svg></svg>".utf8) + [UInt8](repeating: 0, count: 20)) == nil)
        #expect(LinuxElfFolder.pngDimensions(Array(pngHeader(width: 16, height: 16).prefix(20))) == nil)
    }

    @Test func `Each of PNGIcons must be a PNG of its size before building`() throws {
        let directory = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(directory) }
        try FileSystem.write(Data(pngHeader(width: 32, height: 32)), to: directory.appendingPathComponent("32.png"))
        try FileSystem.write(Data(pngHeader(width: 64, height: 48)), to: directory.appendingPathComponent("64.png"))
        try FileSystem.write(Data("<svg/>".utf8), to: directory.appendingPathComponent("48.png"))
        func check(_ lines: String) -> String? {
            error { () throws(BundlerError) in
                let (profile, options) = try profile(folder: lines, icon: false)
                let format = LinuxElfFolder(profile: profile, options: options, configurationDirectory: directory)
                try format.checkBeforeBuilding(toolbox: Toolbox(finding: []), version: AppVersion("1.0.0"))
            }
        }
        #expect(check("    FreeDesktopIcon: { PNGIcons: { 32: 32.png } }") == nil)
        #expect(check("    FreeDesktopIcon: { PNGIcons: { 64: 64.png } }") == """
        Linux.LinuxElfFolder.FreeDesktopIcon.PNGIcons.64 names \(directory
            .appendingPathComponent("64.png")), of 64 by 48 pixels \
        instead of 64 by 64
        """)
        #expect(check("    FreeDesktopIcon: { PNGIcons: { 48: 48.png } }") == """
        Linux.LinuxElfFolder.FreeDesktopIcon.PNGIcons.48 names \(directory
            .appendingPathComponent("48.png")), which isn't a PNG
        """)
    }

    /// The options and the warnings of a `LinuxElfFolder` with the given lines.
    private func optionsAndWarnings(_ lines: String) throws -> (LinuxElfFolder, [String]) {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Linux:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          LinuxElfFolder:
        \(lines)
        """, file: "Distribute.yaml")).profile(named: "Linux", warnings: &warnings)
        guard case let .linuxElfFolder(options) = profile.format else {
            throw BundlerError("the format isn't LinuxElfFolder")
        }
        return (LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Package"), warnings)
    }

    @Test func `The deprecated SVGIcon and PNGIcons still work, with a warning`() throws {
        let (format, warnings) = try optionsAndWarnings("""
            SVGIcon: App.svg
            PNGIcons: { 16: App-16.png }
        """)
        #expect(format.options.svgIcon == "App.svg")
        #expect(format.options.pngIcons == [16: "App-16.png"])
        #expect(format.namedFiles.map(\.key) == ["LinuxElfFolder.SVGIcon", "LinuxElfFolder.PNGIcons.16"])
        #expect(warnings == [
            "Linux.LinuxElfFolder.SVGIcon is deprecated: use Linux.LinuxElfFolder.FreeDesktopIcon.SVGIcon instead",
            "Linux.LinuxElfFolder.PNGIcons is deprecated: use Linux.LinuxElfFolder.FreeDesktopIcon.PNGIcons instead",
        ])
    }

    @Test func `FreeDesktopIcon replaces the deprecated keys, and gives no warning by itself`() throws {
        let (format, warnings) = try optionsAndWarnings("""
            PNGIcons: { 16: Old-16.png }
            FreeDesktopIcon: App.svg
        """)
        #expect(format.options.svgIcon == "App.svg")
        #expect(format.options.pngIcons.isEmpty)
        #expect(warnings == ["""
        Linux.LinuxElfFolder.PNGIcons is deprecated, and is ignored because Linux.LinuxElfFolder.FreeDesktopIcon \
        replaces it
        """])
        #expect(try optionsAndWarnings("    FreeDesktopIcon: { SVGIcon: App.svg }").1.isEmpty)
    }

    // MARK: The .desktop file

    @Test func `The desktop entry has sd-cli bundle's keys, and DesktopEntry's over them`() throws {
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
            version: AppVersion("1.2.3-beta"),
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
            version: AppVersion("1.2.3"),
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

    // MARK: The folder's name

    /// The warnings about the folder's name, with the given lines in `LinuxElfFolder`.
    private func folderWarnings(output: String, _ lines: String = "") throws -> [String] {
        let (profile, options) = try profile(folder: lines)
        return LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Project")
            .folderWarnings(output: output)
    }

    @Test func `An output directory named exactly Linux has a warning`() throws {
        let warnings = try folderWarnings(output: "/Distributables/Linux")
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("the output directory is named Linux") == true)
        for output in ["/Distributables", "/Distributables/linux", "/Distributables/App-Linux", "/Linux/App"] {
            #expect(try folderWarnings(output: output).isEmpty)
        }
    }

    @Test func `A folder packed with wrappe can be named Linux`() throws {
        #expect(try folderWarnings(output: "/Distributables/Linux", "    Packaging: wrappe").isEmpty)
    }

    @Test func `In an archive, the folder's name is RootDirectory's`() throws {
        let named = "    TapeArchive: { FileName: App.tar, RootDirectory: Linux }"
        let warnings = try folderWarnings(output: "/Distributables", named)
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("Linux.LinuxElfFolder.TapeArchive.RootDirectory is named Linux") == true)
        let unnamed = "    TapeArchive: { FileName: App.tar }"
        #expect(try folderWarnings(output: "/Distributables/Linux", unnamed).isEmpty)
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
