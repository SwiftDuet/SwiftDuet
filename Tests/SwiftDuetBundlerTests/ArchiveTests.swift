@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// The archives that replace a distributable: `ZipArchive` on macOS and Windows, `TapeArchive` on Linux, their keys,
/// the tools' arguments, and what they pack.
struct ArchiveTests {
    /// A profile, `Main`, with the given format and its lines, indented by four spaces.
    private func profile(_ format: FormatKey, _ lines: String, warnings: inout [String]) throws(BundlerError)
    -> Profile {
        try ProfileDocument(ConfigMapping.parsing(yaml: """
        Main:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          \(format.rawValue):\(lines.isEmpty ? " {}" : "\n" + lines)
        """, file: "Distribute.yaml")).profile(named: "Main", warnings: &warnings)
    }

    /// The archive of a profile with the given format and lines, or `nil`.
    private func archive(_ format: FormatKey, _ lines: String) throws(BundlerError) -> Archive? {
        var warnings: [String] = []
        return try archive(format, lines, warnings: &warnings)
    }

    /// The archive of a profile with the given format and lines, or `nil`, with the warnings of its keys.
    private func archive(_ format: FormatKey, _ lines: String, warnings: inout [String]) throws(BundlerError)
    -> Archive? {
        let profile = try profile(format, lines, warnings: &warnings)
        switch profile.format {
        case let .macOSAppBundle(options):
            return MacOSAppBundle(profile: profile, options: options, configurationDirectory: "/Package").archive
        case let .windowsExeFolder(options):
            return WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package").archive
        case let .linuxElfFolder(options):
            return LinuxElfFolder(profile: profile, options: options, configurationDirectory: "/Package").archive
        }
    }

    /// The error that reading a profile with the given format and lines gives, or `nil`.
    private func error(_ format: FormatKey, _ lines: String) -> String? {
        do {
            _ = try archive(format, lines)
            return nil
        }
        catch {
            return error.message
        }
    }

    // MARK: Keys

    @Test func `Without an archive's key, the distributable stays as it is`() throws {
        for format in FormatKey.allCases {
            #expect(try archive(format, "") == nil)
        }
    }

    @Test func `A bundle's zip has the highest level by default, and needs ditto`() throws {
        let archive = try archive(.macOSAppBundle, "    ZipArchive: { FileName: MyApp.zip }")
        #expect(archive == .ditto(MacOSAppBundleOptions.ZipArchive(fileName: "MyApp.zip", level: 9)))
        #expect(archive?.requiredTools == [.ditto])
        #expect(archive?.rootDirectory == nil)
        #expect(try self.archive(.macOSAppBundle, "    ZipArchive: { FileName: MyApp.zip, Level: 0 }")
            == .ditto(MacOSAppBundleOptions.ZipArchive(fileName: "MyApp.zip", level: 0)))
    }

    @Test func `A bundle's zip has no RootDirectory, which is an unknown key`() throws {
        var warnings: [String] = []
        let archive = try archive(
            .macOSAppBundle,
            "    ZipArchive: { FileName: MyApp.zip, RootDirectory: MyApp }",
            warnings: &warnings
        )
        #expect(archive?.rootDirectory == nil)
        #expect(warnings ==
            ["Main.MacOSAppBundle.ZipArchive.RootDirectory isn't a key that sd-cli bundle knows, and is ignored"])
    }

    @Test func `A Windows zip is Optimal by default, at the root, and needs PowerShell 7`() throws {
        let archive = try archive(.windowsExeFolder, "    ZipArchive: { FileName: MyApp.zip }")
        #expect(archive == .compressArchive(WindowsExeFolderOptions.ZipArchive(
            fileName: "MyApp.zip",
            level: .optimal,
            rootDirectory: nil
        )))
        #expect(archive?.requiredTools == [.pwsh])
        #expect(try self.archive(.windowsExeFolder, """
            ZipArchive:
              FileName: MyApp-1.2.3.zip
              Level: NoCompression
              RootDirectory: MyApp
        """) == .compressArchive(WindowsExeFolderOptions.ZipArchive(
            fileName: "MyApp-1.2.3.zip",
            level: .noCompression,
            rootDirectory: "MyApp"
        )))
    }

    @Test func `A Linux tar is uncompressed without Compress, and a compressor's level is its highest by default`()
    throws {
        let tar = try archive(.linuxElfFolder, "    TapeArchive: { FileName: MyApp.tar, RootDirectory: MyApp }")
        #expect(tar == .tar(LinuxElfFolderOptions.TapeArchive(
            fileName: "MyApp.tar",
            rootDirectory: "MyApp",
            compression: nil
        )))
        #expect(tar?.requiredTools == [.tar])
        #expect(tar?.rootDirectory == "MyApp")

        let xz = try archive(.linuxElfFolder, """
            TapeArchive:
              FileName: MyApp.tar.xz
              Compress: { Compressor: xz }
        """)
        #expect(xz == .tar(LinuxElfFolderOptions.TapeArchive(
            fileName: "MyApp.tar.xz",
            rootDirectory: nil,
            compression: .init(compressor: .xz, level: 9)
        )))
        #expect(xz?.requiredTools == [.tar, .xz])

        let gz = try archive(.linuxElfFolder, """
            TapeArchive:
              FileName: MyApp.tgz
              Compress: { Compressor: gz, Level: 1 }
        """)
        #expect(gz == .tar(LinuxElfFolderOptions.TapeArchive(
            fileName: "MyApp.tgz",
            rootDirectory: nil,
            compression: .init(compressor: .gz, level: 1)
        )))
        #expect(gz?.requiredTools == [.tar, .gzip])
        #expect(try archive(.linuxElfFolder, """
            TapeArchive: { FileName: MyApp.tar.xz, Compress: { Compressor: xz, Level: 0 } }
        """) != nil)
    }

    @Test(arguments: [
        (FormatKey.macOSAppBundle, "ZipArchive: {}", "Main.MacOSAppBundle.ZipArchive needs FileName"),
        (.windowsExeFolder, "ZipArchive: { Level: Fastest }", "Main.WindowsExeFolder.ZipArchive needs FileName"),
        (.linuxElfFolder, "TapeArchive: { RootDirectory: A }", "Main.LinuxElfFolder.TapeArchive needs FileName"),
        (
            .macOSAppBundle,
            "ZipArchive: { FileName: Out/MyApp.zip }",
            "Main.MacOSAppBundle.ZipArchive.FileName must be a file's name, without /"
        ),
        (
            .windowsExeFolder,
            "ZipArchive: { FileName: \"C:MyApp.zip\" }",
            "Main.WindowsExeFolder.ZipArchive.FileName must be a file's name, without / \\ : * ? \" < > |"
        ),
        (
            .windowsExeFolder,
            "ZipArchive: { FileName: MyApp.zip, RootDirectory: \"..\" }",
            "Main.WindowsExeFolder.ZipArchive.RootDirectory must be a file's name"
        ),
        (
            .linuxElfFolder,
            "TapeArchive: { FileName: \"\" }",
            "Main.LinuxElfFolder.TapeArchive.FileName must be a file's name, without /"
        ),
        (
            .macOSAppBundle,
            "ZipArchive: { FileName: MyApp.zip, Level: 10 }",
            "Main.MacOSAppBundle.ZipArchive.Level must be from 0 to 9"
        ),
        (
            .windowsExeFolder,
            "ZipArchive: { FileName: MyApp.zip, Level: 9 }",
            "Main.WindowsExeFolder.ZipArchive.Level must be one of Optimal, Fastest, NoCompression"
        ),
        (
            .linuxElfFolder,
            "TapeArchive: { FileName: MyApp.tar.gz, Compress: { Level: 9 } }",
            "Main.LinuxElfFolder.TapeArchive.Compress needs Compressor: xz or gz"
        ),
        (
            .linuxElfFolder,
            "TapeArchive: { FileName: MyApp.tar.gz, Compress: { Compressor: gz, Level: 0 } }",
            "Main.LinuxElfFolder.TapeArchive.Compress.Level must be from 1 to 9 with Compressor: gz"
        ),
        (
            .linuxElfFolder,
            "TapeArchive: { FileName: MyApp.tar.bz2, Compress: { Compressor: Bz2 } }",
            "Main.LinuxElfFolder.TapeArchive.Compress.Compressor must be one of xz, gz"
        ),
    ])
    func `Names that aren't a file's, levels out of range and missing keys are errors`(
        format: FormatKey,
        line: String,
        expected: String
    ) {
        let message = error(format, "    " + line)
        #expect(message?.hasPrefix(expected) == true, "\(message ?? "no error")")
    }

    @Test func `A name with an extension that isn't the archive's usual one gets a warning`() throws {
        let zip = try archive(.macOSAppBundle, "    ZipArchive: { FileName: MyApp }")
        #expect(zip?.fileNameWarning(profile: "Main") == """
        Main.MacOSAppBundle.ZipArchive.FileName is MyApp, which doesn't end in .zip, as a zip usually does
        """)
        #expect(try archive(.windowsExeFolder, "    ZipArchive: { FileName: MyApp.ZIP }")?
            .fileNameWarning(profile: "Main") == nil)

        let xz = try archive(.linuxElfFolder, """
            TapeArchive: { FileName: MyApp.tar.gz, Compress: { Compressor: xz } }
        """)
        #expect(xz?.fileNameWarning(profile: "Main") == """
        Main.LinuxElfFolder.TapeArchive.FileName is MyApp.tar.gz, which doesn't end in .tar.xz or .txz, as a tar \
        compressed with xz usually does
        """)
        #expect(try archive(.linuxElfFolder, "    TapeArchive: { FileName: MyApp.txz, Compress: { Compressor: xz } }")?
            .fileNameWarning(profile: "Main") == nil)
        #expect(try archive(.linuxElfFolder, "    TapeArchive: { FileName: MyApp.tar.xz }")?
            .fileNameWarning(profile: "Main")?.hasSuffix("as an uncompressed tar usually does") == true)
    }

    // MARK: The tools' arguments

    @Test func `ditto zips the directory's contents without their metadata, at the level`() {
        #expect(Archive.dittoArguments(source: "/Work/Contents", archive: "/Work/Archive.zip", level: 9) == [
            "-c",
            "-k",
            "--norsrc",
            "--noextattr",
            "--noacl",
            "--noqtn",
            "--zlibCompressionLevel",
            "9",
            "/Work/Contents",
            "/Work/Archive.zip",
        ])
    }

    @Test func `Compress-Archive takes the paths from the environment, and the level by its name`() {
        let script = Archive.compressArchiveScript(level: .fastest)
        #expect(script.contains("Get-ChildItem -LiteralPath $env:SDBUNDLER_ARCHIVE_SOURCE -Force"))
        #expect(script.contains("-DestinationPath $env:SDBUNDLER_ARCHIVE -CompressionLevel Fastest"))
        #expect(script.hasPrefix("$ErrorActionPreference = 'Stop'; "))
        #expect(!script.contains("\""))
    }

    @Test func `tar packs the directory's entries owned by root, and the compressors replace the tar`() {
        #expect(Archive.tarArguments(source: "/Work/Contents", archive: "/Work/Archive.tar", entries: ["-a", "b"]) == [
            "--create",
            "--file",
            "/Work/Archive.tar",
            "--directory",
            "/Work/Contents",
            "--owner=0",
            "--group=0",
            "--numeric-owner",
            "--",
            "-a",
            "b",
        ])
        #expect(Archive.compressorArguments(.init(compressor: .xz, level: 6), file: "/Work/Archive.tar")
            == ["--compress", "-6", "--", "/Work/Archive.tar"])
        #expect(Archive.compressorArguments(.init(compressor: .gz, level: 9), file: "/Work/Archive.tar")
            == ["--no-name", "-9", "--", "/Work/Archive.tar"])
    }

    // MARK: What the archives pack

    /// An output directory with the `.gitignore` that keeps it empty in git and a file of an earlier distributable,
    /// which no archive takes.
    private func outputDirectory(in root: String) throws -> String {
        let output = root.appendingPathComponent("Distributables")
        try FileSystem.createDirectory(output)
        try FileSystem.write(Data("*\n!.gitignore\n".utf8), to: output.appendingPathComponent(".gitignore"))
        try FileSystem.write(Data("old".utf8), to: output.appendingPathComponent("Old.txt"))
        return output
    }

    /// Writes the files of a distributable, with a resource bundle in a directory, into a folder.
    private func assemble(_ files: [String], in folder: String) throws(BundlerError) {
        for file in files {
            let path = folder.appendingPathComponent(file)
            try FileSystem.createDirectory(path.removingLastPathComponent)
            try FileSystem.write(Data(file.utf8), to: path)
        }
    }

    /// The paths of the files in an archive, as `tool` lists them with `arguments`, without those of directories. A
    /// path written with `\`, as Windows PowerShell 5.1's `Compress-Archive` writes them, stays as it is.
    private func entries(
        _ tool: String,
        _ arguments: [String],
        environment: [String: String] = [:]
    ) throws -> [String] {
        try Subprocess.run(tool, arguments, environment: environment)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasSuffix("/") }
            .sorted()
    }

    #if os(macOS)
        @Test func `ditto zips the bundle alone, and the output directory gets only the zip`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let output = try outputDirectory(in: root)
            let archive = Archive.ditto(MacOSAppBundleOptions.ZipArchive(fileName: "MyApp.zip", level: 9))
            let toolbox = try Toolbox(finding: archive.requiredTools)
            var messages: [BundlerMessage] = []

            for _ in 1 ... 2 {
                let path = try archive.make(in: output, toolbox: toolbox, report: { messages.append($0) }) {
                    folder throws(BundlerError) in
                    try assemble(
                        ["Example.app/Contents/Info.plist", "Example.app/Contents/Resources/A.bundle/a.txt"],
                        in: folder
                    )
                }
                #expect(path == output.appendingPathComponent("MyApp.zip"))
            }
            #expect(try FileSystem.contents(of: output) == [".gitignore", "MyApp.zip", "Old.txt"])
            // Without __MACOSX, even when macOS gives the files the extended attribute com.apple.provenance.
            #expect(try entries("/usr/bin/zipinfo", ["-1", output.appendingPathComponent("MyApp.zip")]) == [
                "Example.app/Contents/Info.plist",
                "Example.app/Contents/Resources/A.bundle/a.txt",
            ])
            #expect(messages.last == .progress("Zipped the bundle into MyApp.zip with ditto, at compression level 9"))
        }

        @Test func `ditto zips a disk image alone when the bundle is in one`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let output = try outputDirectory(in: root)
            let archive = Archive.ditto(MacOSAppBundleOptions.ZipArchive(fileName: "MyApp.zip", level: 9))
            var messages: [BundlerMessage] = []
            _ = try archive.make(
                in: output,
                subject: "MyApp.dmg",
                toolbox: Toolbox(finding: archive.requiredTools),
                report: { messages.append($0) }
            ) { folder throws(BundlerError) in
                try assemble(["MyApp.dmg"], in: folder)
            }
            #expect(try entries("/usr/bin/zipinfo", ["-1", output.appendingPathComponent("MyApp.zip")]) == [
                "MyApp.dmg",
            ])
            #expect(messages.last == .progress("Zipped MyApp.dmg into MyApp.zip with ditto, at compression level 9"))
        }
    #endif

    #if os(Windows)
        @Test func `Compress-Archive zips the folder alone, in RootDirectory`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let output = try outputDirectory(in: root)
            let archive = Archive.compressArchive(WindowsExeFolderOptions.ZipArchive(
                fileName: "MyApp",
                level: .optimal,
                rootDirectory: "MyApp"
            ))
            let toolbox = try Toolbox(finding: archive.requiredTools)
            let path = try archive.make(in: output, toolbox: toolbox, report: { _ in }) { folder throws(BundlerError) in
                try assemble(["MyApp.exe", "MyApp_MyApp.resources/a.txt", "Licenses/SwiftDuet.txt"], in: folder)
            }
            #expect(path == output.appendingPathComponent("MyApp"))
            #expect(try FileSystem.contents(of: output) == [".gitignore", "MyApp", "Old.txt"])
            // Listed by .NET, as the zip has them, and not by the tar on the PATH, which may be Git's GNU tar, which
            // reads C: as a remote host.
            let listing = """
            Add-Type -AssemblyName System.IO.Compression.FileSystem; \
            $zip = [System.IO.Compression.ZipFile]::OpenRead($env:SDBUNDLER_TEST_ZIP); \
            $zip.Entries | ForEach-Object { $_.FullName }; $zip.Dispose()
            """
            #expect(try entries(
                toolbox.path(of: .pwsh),
                ["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", listing],
                environment: ["SDBUNDLER_TEST_ZIP": path]
            ) == [
                "MyApp/Licenses/SwiftDuet.txt",
                "MyApp/MyApp.exe",
                "MyApp/MyApp_MyApp.resources/a.txt",
            ])
        }
    #else
        @Test func `tar packs the folder alone, and gzip compresses it`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let output = try outputDirectory(in: root)
            let files = ["MyApp", "MyApp_MyApp.resources/a.txt", "Licenses/SwiftDuet.txt", "org.example.app.desktop"]

            let plain = Archive.tar(LinuxElfFolderOptions.TapeArchive(
                fileName: "MyApp.tar",
                rootDirectory: nil,
                compression: nil
            ))
            let tar = try plain.make(in: output, toolbox: Toolbox(finding: plain.requiredTools), report: { _ in }) {
                folder throws(BundlerError) in
                try assemble(files, in: folder)
            }
            let toolbox = try Toolbox(finding: [.tar, .gzip])
            #expect(try entries(toolbox.path(of: .tar), ["-tf", tar]) == files.sorted())

            let compressed = Archive.tar(LinuxElfFolderOptions.TapeArchive(
                fileName: "MyApp.tar.gz",
                rootDirectory: "MyApp-1.2.3",
                compression: .init(compressor: .gz, level: 9)
            ))
            let tgz = try compressed
                .make(in: output, toolbox: toolbox, report: { _ in }) { folder throws(BundlerError) in
                    try assemble(files, in: folder)
                }
            #expect(try FileSystem.contents(of: output) == [".gitignore", "MyApp.tar", "MyApp.tar.gz", "Old.txt"])
            #expect(try entries(toolbox.path(of: .tar), ["-tzf", tgz]) == files.map { "MyApp-1.2.3/" + $0 }.sorted())
        }
    #endif
}
