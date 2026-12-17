import Foundation
import PathWorks

// MARK: - Archive

/// Archive container produced from a distributable: a `.zip` bundle on macOS, a `.zip` folder on Windows, or a `.tar`
/// archive on Linux.
///
/// The distributable is assembled inside a temporary directory and archived from there so unrelated files in the output
/// directory (such as `.gitignore` or leftovers from previous builds) are excluded; only the final archive is placed in
/// the output directory:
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
    /// macOS app bundle zip archive created with `ditto`.
    case ditto(MacOSAppBundleOptions.ZipArchive)
    /// Windows folder zip archive created with PowerShell `Compress-Archive`.
    case compressArchive(WindowsExeFolderOptions.ZipArchive)
    /// Linux folder tarball created with GNU tar (optionally compressed with `xz` or `gzip`).
    case tar(LinuxElfFolderOptions.TapeArchive)

    /// Output archive file name placed in the output directory.
    var fileName: String {
        switch self {
        case let .ditto(options): options.fileName
        case let .compressArchive(options): options.fileName
        case let .tar(options): options.fileName
        }
    }

    /// Optional subdirectory wrapping the distributable inside the archive (`nil` when placed at the archive root, as
    /// is always the case for app bundles).
    var rootDirectory: String? {
        switch self {
        case .ditto: nil
        case let .compressArchive(options): options.rootDirectory
        case let .tar(options): options.rootDirectory
        }
    }

    /// External tools required to build this archive.
    var requiredTools: [Tool] {
        switch self {
        case .ditto: [.ditto]
        case .compressArchive: [.pwsh]
        case let .tar(options): [.tar] + (options.compression.map { [$0.compressor.tool] } ?? [])
        }
    }

    /// Profile key path used in diagnostics, such as `MacOSAppBundle.ZipArchive`.
    var key: String {
        switch self {
        case .ditto: "\(FormatKey.macOSAppBundle.rawValue).ZipArchive"
        case .compressArchive: "\(FormatKey.windowsExeFolder.rawValue).ZipArchive"
        case .tar: "\(FormatKey.linuxElfFolder.rawValue).TapeArchive"
        }
    }

    /// Expected file extensions for this archive type, ordered with the standard extension first.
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

    /// Returns a warning if `fileName` does not match ``fileExtensions`` (which platforms rely on when opening
    /// archives, e.g. naming an `xz`-compressed tar `.tar.gz`).
    ///
    /// - Parameter profile: Profile name used in diagnostics.
    /// - Returns: Warning message, or `nil` if the extension matches (case-insensitively).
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

    /// Assembles the distributable via `assemble` in a temporary staging directory, archives it, and copies the archive
    /// into `output` (replacing any existing archive with the same name).
    ///
    /// - Parameters:
    ///   - output: Absolute path to the output directory (created if missing).
    ///   - subject: File name of the disk image or installer package that `assemble` puts in the staging directory
    /// instead of the distributable, for the progress message, or `nil`.
    ///   - toolbox: Resolved tools including ``requiredTools``.
    ///   - report: Progress callback.
    ///   - assemble: Closure populating the provided empty staging directory (already scoped to ``rootDirectory`` if
    /// configured).
    /// - Returns: Absolute path to the resulting archive.
    /// - Throws: ``BundlerError`` if assembly, archiving, or copying fails.
    func make(
        in output: String,
        subject: String? = nil,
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
        report(.progress(packingDescription(subject: subject)))
        return archive
    }

    /// Progress summary reported after ``make(in:subject:toolbox:report:assemble:)`` finishes.
    ///
    /// - Parameter subject: File name of the disk image or installer package that was zipped, or `nil` for the
    /// distributable itself.
    private func packingDescription(subject: String?) -> String {
        let inside = rootDirectory.map { ", in \($0)" } ?? ""
        return switch self {
        case let .ditto(options):
            "Zipped \(subject ?? "the bundle") into \(fileName) with ditto, at compression level \(options.level)"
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

    /// Archives the contents of `directory` inside `work` and returns the resulting archive path.
    ///
    /// - Parameters:
    ///   - directory: Absolute path to the root directory to pack.
    ///   - work: Absolute path to the temporary working directory for intermediate files and output archive.
    ///   - toolbox: Resolved tools including ``requiredTools``.
    /// - Returns: Absolute path to the created archive.
    /// - Throws: ``BundlerError`` if reading `directory` or running the archiver fails.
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

    /// `ditto` arguments to zip `source` directly at archive root without resource forks, extended attributes, ACLs,
    /// or quarantine flags.
    ///
    /// macOS attaches `com.apple.provenance` to created files, which `--sequesterRsrc` would preserve as `._*`
    /// AppleDouble entries under `__MACOSX`; app bundles should omit them because signatures and stapled tickets live
    /// inside the bundle and `codesign` rejects resource forks.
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

    /// Environment variable passing the source directory path to ``compressArchiveScript(level:)``.
    static let sourceVariable = "SDBUNDLER_ARCHIVE_SOURCE"

    /// Environment variable passing the destination archive path to ``compressArchiveScript(level:)``.
    static let archiveVariable = "SDBUNDLER_ARCHIVE"

    /// PowerShell snippet invoking `Compress-Archive` on all items (including hidden files) at archive root. Reads
    /// paths from environment variables to avoid shell quoting issues and suppresses the progress bar for speed.
    static func compressArchiveScript(level: WindowsExeFolderOptions.ZipArchive.CompressionLevel) -> String {
        [
            "$ErrorActionPreference = 'Stop'",
            "$ProgressPreference = 'SilentlyContinue'",
            "$items = @(Get-ChildItem -LiteralPath $env:\(sourceVariable) -Force | ForEach-Object { $_.FullName })",
            "Compress-Archive -LiteralPath $items -DestinationPath $env:\(archiveVariable) "
                + "-CompressionLevel \(level.rawValue)",
        ].joined(separator: "; ")
    }

    /// GNU tar arguments packing `entries` from `source` at archive root owned by `0:0` so archives omit build-host
    /// user/group metadata.
    static func tarArguments(source: String, archive: String, entries: [String]) -> [String] {
        ["--create", "--file", archive, "--directory", source, "--owner=0", "--group=0", "--numeric-owner", "--"]
            + entries
    }

    /// Arguments for `xz` or `gzip` to compress `file` in place with the compressor suffix (`--no-name` omits original
    /// name and timestamp in `gzip` for reproducible output).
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
    /// Tool executable implementing this compressor.
    var tool: Tool {
        switch self {
        case .xz: .xz
        case .gz: .gzip
        }
    }

    /// File extension added by this compressor.
    var suffix: String {
        switch self {
        case .xz: ".xz"
        case .gz: ".gz"
        }
    }
}
