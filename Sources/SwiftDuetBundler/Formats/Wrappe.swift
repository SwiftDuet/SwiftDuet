import Foundation
import PathWorks

// MARK: - Wrappe

/// Packages a folder into a single self-extracting executable using [wrappe](https://github.com/Systemcluster/wrappe)
/// (`Packaging: wrappe` on Windows and Linux).
///
/// The resulting binary runs wrappe's unpacker, extracting the folder on first launch per version into the user's local
/// app data directory (`%LOCALAPPDATA%` on Windows, `~/.local/share` on Linux) keyed by the application ID, then
/// launching the inner executable with the inherited working directory. Resource bundles sit beside the executable
/// inside that folder so `Bundle.module` locates them.
enum Wrappe {
    /// Packs `folder` into a single executable at `packed`.
    ///
    /// - Parameters:
    ///   - folder: Absolute path to the source folder.
    ///   - command: Executable file name inside `folder`.
    ///   - packed: Absolute output path for the packed executable (replaced if present).
    ///   - appID: Application identifier used as the extraction directory name.
    ///   - buildNumber: Optional profile build number.
    ///   - compressionLevel: Zstandard compression level in ``Packaging/wrappeCompressionLevels``.
    ///   - context: Assembly context providing version and tools.
    /// - Throws: ``BundlerError`` if reading `folder` fails or `wrappe` exits with an error.
    static func pack(
        _ folder: String,
        command: String,
        into packed: String,
        appID: String,
        buildNumber: Int?,
        compressionLevel: Int,
        context: AssemblyContext
    ) throws(BundlerError) {
        let versionString = try unpackVersion(
            version: context.version,
            buildNumber: buildNumber,
            digest: FolderDigest.sha256(
                of: folder,
                toolbox: context.toolbox,
                temporaryDirectory: context.temporaryDirectory
            )
        )
        if FileSystem.exists(packed) {
            try FileSystem.remove(packed)
        }
        try Subprocess.run(context.toolbox.path(of: .wrappe), [
            "--unpack-target",
            "local",
            "--unpack-directory",
            appID,
            "--version-string",
            versionString,
            "--console",
            "auto",
            "--current-dir",
            "inherit",
            "--show-information",
            "none",
            "--compression",
            String(compressionLevel),
            folder,
            command,
            packed,
        ])
        context.report(.progress("""
        Packed the folder into \(command) with wrappe, version \(versionString), compression level \(compressionLevel)
        """))
    }

    /// Computes the extraction version tag passed to wrappe: version, optional build number, and the first 8 hex digits
    /// of the folder digest (so distinct builds of the same version extract separately), replacing characters
    /// disallowed in Windows file names with `-`.
    ///
    /// - Parameters:
    ///   - version: Application version.
    ///   - buildNumber: Optional build number.
    ///   - digest: Hex-encoded SHA-256 digest of the folder.
    /// - Returns: Sanitised version string.
    static func unpackVersion(version: AppVersion, buildNumber: Int?, digest: String) -> String {
        let parts = [version.text] + (buildNumber.map { [String($0)] } ?? []) + [String(digest.prefix(8))]
        return .init(parts.joined(separator: "-").map { #"<>:"/\|?*"#.contains($0) ? "-" : $0 })
    }
}
