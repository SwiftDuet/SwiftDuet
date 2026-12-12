import Foundation
import PathWorks

// MARK: - Archive

/// An archive into which sd-cli bundle packs a distributable, which the output directory then holds instead of it: a
/// zip of the bundle on macOS, a zip of the folder on Windows, and a tar of the folder on Linux.
///
/// The format assembles the distributable in a temporary directory, and the archive takes only what's there, so it has
/// what sd-cli bundle made and none of the output directory's other files, such as the `.gitignore` that keeps it empty
/// in git, or those that an earlier distributable left; the output directory gets the archive alone:
///
/// ```swift
/// let archive = Archive.tar(tapeArchive)
/// let path = try archive.make(in: "/Projects/UUIDBar/Distributables", toolbox: toolbox, report: report) {
///     folder throws(BundlerError) in
///     try format.assemble(context, at: format.destination(in: folder))
/// }
/// // /Projects/UUIDBar/Distributables/UUIDBar.tar.xz
/// ```
enum Archive: Equatable, Sendable {
    /// A zip of the application bundle, made with `ditto`, with the bundle at its root.
    case ditto(MacOSAppBundleOptions.ZipArchive)
    /// A zip of the Windows folder, made with PowerShell 7's `Compress-Archive`.
    case compressArchive(WindowsExeFolderOptions.ZipArchive)
    /// A tar of the Linux folder, made with GNU tar, and compressed with `xz` or `gzip` if the profile asks.
    case tar(LinuxElfFolderOptions.TapeArchive)

    /// The archive's name in the output directory.
    var fileName: String {
        switch self {
        case let .ditto(options): options.fileName
        case let .compressArchive(options): options.fileName
        case let .tar(options): options.fileName
        }
    }

    /// The directory inside the archive that holds the distributable's files, or `nil` for the archive's root. A
    /// bundle is a directory itself, so it's always at the root.
    var rootDirectory: String? {
        switch self {
        case .ditto: nil
        case let .compressArchive(options): options.rootDirectory
        case let .tar(options): options.rootDirectory
        }
    }

    /// The tools that make the archive.
    var requiredTools: [Tool] {
        switch self {
        case .ditto: [.ditto]
        case .compressArchive: [.pwsh]
        case let .tar(options): [.tar] + (options.compression.map { [$0.compressor.tool] } ?? [])
        }
    }

    /// The archive's key in the profile, such as `MacOSAppBundle.ZipArchive`, for the messages.
    var key: String {
        switch self {
        case .ditto: "\(FormatKey.macOSAppBundle.rawValue).ZipArchive"
        case .compressArchive: "\(FormatKey.windowsExeFolder.rawValue).ZipArchive"
        case .tar: "\(FormatKey.linuxElfFolder.rawValue).TapeArchive"
        }
    }

    /// The extensions that the archive's name usually ends in, the usual one first.
    var fileExtensions: [String] {
        switch self {
        case .ditto, .compressArchive:
            [".zip"]
        case let .tar(options):
            switch options.compression?.compressor {
            case nil: [".tar"]
            case .xz: [".tar.xz", ".txz"]
            case .gz: [".tar.gz", ".tgz"]
            }
        }
    }

    /// A warning when the archive's name doesn't end in one of ``fileExtensions``, which the systems use to know how
    /// to open it, such as a `.tar.gz` whose tar `xz` compresses.
    ///
    /// - Parameter profile: The profile's name, for the message.
    /// - Returns: The warning, or `nil` if the name ends as it should, whatever its case.
    func fileNameWarning(profile: String) -> String? {
        let name = fileName.lowercased()
        guard !fileExtensions.contains(where: { name.hasSuffix($0) }) else {
            return nil
        }
        let kind = switch self {
        case .ditto, .compressArchive:
            "a zip"
        case let .tar(options):
            switch options.compression?.compressor {
            case nil: "an uncompressed tar"
            case .xz: "a tar compressed with xz"
            case .gz: "a tar compressed with gzip"
            }
        }
        return """
        \(profile).\(key).FileName is \(fileName), which doesn't end in \
        \(fileExtensions.joined(separator: " or ")), as \(kind) usually does
        """
    }

    /// Makes the archive: lets `assemble` make the distributable in a temporary directory, packs what's there, and
    /// puts the archive in the output directory, replacing one of the same name.
    ///
    /// - Parameters:
    ///   - output: The absolute path of the output directory, which is created if needed.
    ///   - toolbox: The tools, among them ``requiredTools``.
    ///   - report: Where the progress goes.
    ///   - assemble: Makes the distributable in the directory it's given, which exists and is empty: in
    /// ``rootDirectory`` when there's one, or else in the directory whose contents go at the archive's root.
    /// - Returns: The absolute path of the archive.
    /// - Throws: ``BundlerError`` if `assemble` throws, or the archive can't be made or copied.
    func make(
        in output: String,
        toolbox: Toolbox,
        report: (BundlerMessage) -> Void,
        assemble: (String) throws(BundlerError) -> Void
    ) throws(BundlerError) -> String {
        let work = try FileSystem.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: work) }
        let contents = work.appendingPathComponent("Contents")
        let folder = rootDirectory.map { contents.appendingPathComponent($0) } ?? contents
        try FileSystem.createDirectory(folder)
        try assemble(folder)

        let packed = try pack(contents, in: work, toolbox: toolbox)
        let archive = output.appendingPathComponent(fileName)
        try FileSystem.createDirectory(output)
        try FileSystem.copy(packed, to: archive)
        report(.progress(packingDescription))
        return archive
    }

    /// What ``make(in:toolbox:report:assemble:)`` reports once the archive is made.
    private var packingDescription: String {
        let inside = rootDirectory.map { ", in \($0)" } ?? ""
        return switch self {
        case let .ditto(options):
            "Zipped the bundle into \(fileName) with ditto, at compression level \(options.level)"
        case let .compressArchive(options):
            """
            Zipped the folder into \(fileName)\(inside) with Compress-Archive, at compression level \
            \(options.level.rawValue)
            """
        case let .tar(options):
            if let compression = options.compression {
                """
                Packed the folder into \(fileName)\(inside) with tar, compressed with \
                \(compression.compressor.tool.rawValue) at level \(compression.level)
                """
            }
            else {
                "Packed the folder into \(fileName)\(inside) with tar, uncompressed"
            }
        }
    }

    /// Packs what's in a directory, at the archive's root, into an archive in a working directory.
    ///
    /// - Parameters:
    ///   - directory: The absolute path of the directory.
    ///   - work: The absolute path of the working directory, where the archive and its intermediate files go.
    ///   - toolbox: The tools, among them ``requiredTools``.
    /// - Returns: The absolute path of the archive.
    /// - Throws: ``BundlerError`` if the directory can't be read or a tool fails.
    func pack(_ directory: String, in work: String, toolbox: Toolbox) throws(BundlerError) -> String {
        switch self {
        case let .ditto(options):
            let archive = work.appendingPathComponent("Archive.zip")
            try Subprocess.run(
                toolbox.path(of: .ditto),
                Self.dittoArguments(source: directory, archive: archive, level: options.level)
            )
            return archive
        case let .compressArchive(options):
            // Compress-Archive adds .zip to a name that doesn't end in it, so the archive is renamed afterwards.
            let archive = work.appendingPathComponent("Archive.zip")
            try Subprocess.run(
                toolbox.path(of: .pwsh),
                [
                    "-NoLogo",
                    "-NoProfile",
                    "-NonInteractive",
                    "-Command",
                    Self.compressArchiveScript(level: options.level),
                ],
                environment: [Self.sourceVariable: directory, Self.archiveVariable: archive]
            )
            return archive
        case let .tar(options):
            let archive = work.appendingPathComponent("Archive.tar")
            try Subprocess.run(
                toolbox.path(of: .tar),
                Self.tarArguments(source: directory, archive: archive, entries: FileSystem.contents(of: directory))
            )
            guard let compression = options.compression else {
                return archive
            }
            try Subprocess.run(
                toolbox.path(of: compression.compressor.tool),
                Self.compressorArguments(compression, file: archive)
            )
            return archive + compression.compressor.suffix
        }
    }

    // MARK: The tools' arguments

    /// The arguments of `ditto` that zip what's in a directory, at the archive's root, at a level of zlib's
    /// compression, without resource forks, extended attributes, ACLs or quarantine.
    ///
    /// macOS gives every file that sd-cli bundle writes the extended attribute `com.apple.provenance`, which the
    /// Finder's way, `--sequesterRsrc`, would keep in a `._` file of `__MACOSX` for each of the bundle's files. A
    /// bundle needs none of them: its signature and its stapled ticket are files, and `codesign` refuses resource
    /// forks.
    static func dittoArguments(source: String, archive: String, level: Int) -> [String] {
        [
            "-c",
            "-k",
            "--norsrc",
            "--noextattr",
            "--noacl",
            "--noqtn",
            "--zlibCompressionLevel",
            String(level),
            source,
            archive,
        ]
    }

    /// The environment variable that gives ``compressArchiveScript(level:)`` the directory whose contents it zips.
    static let sourceVariable = "SDBUNDLER_ARCHIVE_SOURCE"

    /// The environment variable that gives ``compressArchiveScript(level:)`` the archive to make.
    static let archiveVariable = "SDBUNDLER_ARCHIVE"

    /// The PowerShell command that zips what's in a directory, hidden files included, at the archive's root, with
    /// `Compress-Archive`. The paths come from environment variables, so that the command has no text of the profile's
    /// or the system's, and nothing to quote; the progress bar, which slows `Compress-Archive` down, is hidden.
    static func compressArchiveScript(level: WindowsExeFolderOptions.ZipArchive.CompressionLevel) -> String {
        [
            "$ErrorActionPreference = 'Stop'",
            "$ProgressPreference = 'SilentlyContinue'",
            "$items = @(Get-ChildItem -LiteralPath $env:\(sourceVariable) -Force | ForEach-Object { $_.FullName })",
            "Compress-Archive -LiteralPath $items -DestinationPath $env:\(archiveVariable) "
                + "-CompressionLevel \(level.rawValue)",
        ].joined(separator: "; ")
    }

    /// The arguments of GNU tar that pack the entries of a directory, at the archive's root, owned by root, so that
    /// the archive doesn't carry the name of the user who made it, and the files of who extracts it as root are root's.
    static func tarArguments(source: String, archive: String, entries: [String]) -> [String] {
        ["--create", "--file", archive, "--directory", source, "--owner=0", "--group=0", "--numeric-owner", "--"]
            + entries
    }

    /// The arguments of `xz` or `gzip` that compress a file into one with the compressor's suffix, which replaces it;
    /// `gzip` keeps neither the file's name nor its time inside, so that two archives of the same files are the same.
    static func compressorArguments(
        _ compression: LinuxElfFolderOptions.TapeArchive.Compression,
        file: String
    ) -> [String] {
        switch compression.compressor {
        case .xz: ["--compress", "-\(compression.level)", "--", file]
        case .gz: ["--no-name", "-\(compression.level)", "--", file]
        }
    }
}

// MARK: - Compressor

extension LinuxElfFolderOptions.TapeArchive.Compressor {
    /// The tool that compresses.
    var tool: Tool {
        switch self {
        case .xz: .xz
        case .gz: .gzip
        }
    }

    /// The suffix that the tool adds to the file it compresses.
    var suffix: String {
        switch self {
        case .xz: ".xz"
        case .gz: ".gz"
        }
    }
}
